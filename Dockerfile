# =============================
# Stage 1 — Base image
# Provides Node.js, pnpm, and Turbo for all later stages
# =============================
FROM node:24.19.0-alpine AS base

# Set the working directory inside the container
WORKDIR /app

# Enable corepack so pnpm can be used
RUN corepack enable

# Install Turbo globally for monorepo tasks, pinned to match the version in
# package.json so this build stays reproducible instead of picking up
# whatever is newest on npm at build time
RUN npm install -g turbo@2.10.8


# =============================
# Stage 2 — Prune
# Reduces the monorepo down to only the selected app and its dependencies
# =============================
FROM base AS prune

# npm name of the app to prune, e.g. "text-case-converter" - turbo prune
# requires the package.json "name" field here, not a workspace path
ARG PACKAGE_NAME

# Copy the entire repo (required for Turbo prune)
COPY . .

# Prune the repo for the selected app
RUN turbo prune ${PACKAGE_NAME} --docker


# =============================
# Stage 3 — Build
# Installs deps and builds the selected app for production
# =============================
FROM base AS build

# Copy pruned package.json files
COPY --from=prune /app/out/json/ ./

# Copy pruned pnpm lockfile
COPY --from=prune /app/out/pnpm-lock.yaml ./

# Install dependencies before copying the full source so this layer remains
# cached when only application code changes. If the npm_token build secret
# is provided, the auth token is appended to .npmrc before install and
# removed immediately after so no credentials are stored in the image.
RUN --mount=type=secret,id=npm_token,required=false \
    if [ -f /run/secrets/npm_token ] && [ -s /run/secrets/npm_token ]; then \
    printf "\n//npm.pkg.github.com/:_authToken=%s\n" "$(cat /run/secrets/npm_token)" >> .npmrc; \
    fi && \
    pnpm install --frozen-lockfile && \
    rm -f .npmrc

# Copy pruned full source code
COPY --from=prune /app/out/full/ ./

# npm name of the app to build, e.g. "text-case-converter"
ARG PACKAGE_NAME

# Build the selected app with Turbo
RUN pnpm exec turbo run build --filter=${PACKAGE_NAME}...


# =============================
# Stage 4 — Runtime
# Serves the built app using Nginx
# =============================
FROM nginx:1.31.3-alpine AS runtime

# Workspace path of the app being served, e.g. "apps/text-case-converter" -
# used to locate the build output and nginx config, since it can differ
# from PACKAGE_NAME (a scoped npm name isn't a valid filesystem path)
ARG PACKAGE_PATH

# Copy built static files from the build stage
COPY --from=build /app/${PACKAGE_PATH}/dist /usr/share/nginx/html

# Copy the app's own Nginx server configuration for SPA routing
COPY ${PACKAGE_PATH}/nginx.conf /etc/nginx/conf.d/default.conf

# Expose port 80 for HTTP traffic
EXPOSE 80

# Start Nginx in the foreground
CMD ["nginx", "-g", "daemon off;"]