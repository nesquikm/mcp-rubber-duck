# Multi-stage build for optimal size
# The builder always runs on the build host's own platform: Node under QEMU can
# die with "Illegal instruction" in `npm ci` and hang the arm64 build. That is
# safe only while production dependencies are pure JS (no native addons), since
# the runtime stage copies node_modules across architectures.
FROM --platform=$BUILDPLATFORM node:22-alpine AS builder

# Set working directory
WORKDIR /app

# Copy package files
COPY package*.json ./

# Install dependencies
RUN npm ci

# Copy source code
COPY . .

# Build the application
RUN npm run build

# Drop dev dependencies here, so no npm/node command runs under QEMU below
RUN npm prune --omit=dev

# Production stage
FROM node:22-alpine

# Install dumb-init for proper signal handling
RUN apk add --no-cache dumb-init=1.2.5-r4

# Create app user
RUN addgroup -g 1001 -S nodejs && \
    adduser -S nodejs -u 1001

# Set working directory
WORKDIR /app

# Copy package files
COPY package*.json ./

# Copy the already pruned node_modules from builder
COPY --from=builder /app/node_modules ./node_modules

# Copy built application from builder
COPY --from=builder /app/dist ./dist

# Drop the global npm CLI.
# npm is only needed at build time; the runtime starts with `node dist/index.js`,
# so removing it strips build-tooling CVEs (tar, picomatch, ip-address, …) that
# Trivy would otherwise flag in /usr/local/lib/node_modules/npm.
RUN rm -rf /usr/local/lib/node_modules/npm /usr/local/bin/npm /usr/local/bin/npx

# Copy configuration examples
COPY config/config.example.json ./config/

# Change ownership
RUN chown -R nodejs:nodejs /app

# Switch to non-root user
USER nodejs

# In HTTP mode the container listens on all interfaces (see below)
ENV MCP_HTTP_HOST=0.0.0.0

# Default transport is stdio (no port). Opt-in HTTP mode: set MCP_TRANSPORT=http
# to serve Streamable HTTP at /mcp on port 3000. The container binds 0.0.0.0 so
# the published port is reachable, which makes MCP_HTTP_TOKEN required in HTTP
# mode (the server refuses to start without it), e.g.:
#   docker run -p 3000:3000 -e MCP_TRANSPORT=http -e MCP_HTTP_TOKEN=... <image>
# The Host header must be localhost or a name listed in MCP_HTTP_ALLOWED_HOSTS,
# e.g. -e MCP_HTTP_ALLOWED_HOSTS=duck.example.com
EXPOSE 3000

# Add healthcheck for monitoring
HEALTHCHECK --interval=30s --timeout=10s --retries=3 --start-period=30s \
  CMD node -e "process.exit(0)" || exit 1

# Use dumb-init to handle signals properly
ENTRYPOINT ["dumb-init", "--"]

# Start the application
CMD ["node", "dist/index.js"]