# syntax=docker/dockerfile:1
FROM node:22-alpine AS deps
WORKDIR /app
COPY services/gateway/package.json services/gateway/package-lock.json ./
RUN npm ci --omit=dev --no-audit --no-fund && npm cache clean --force

FROM node:22-alpine AS runtime
LABEL org.opencontainers.image.title="microshop-gateway"
ENV NODE_ENV=production PORT=8080 FRONTEND_DIR=/app/frontend
WORKDIR /app
COPY --from=deps --chown=node:node /app/node_modules ./node_modules
COPY --chown=node:node services/gateway/package.json ./
COPY --chown=node:node services/gateway/src ./src
COPY --chown=node:node frontend ./frontend
COPY docker/entrypoint.sh /usr/local/bin/entrypoint.sh
# hadolint ignore=DL3018
RUN apk --no-cache upgrade && apk add --no-cache su-exec \
 && rm -rf /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/corepack \
      /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack \
      /opt/yarn* /usr/local/bin/yarn /usr/local/bin/yarnpkg \
 && chmod 0555 /usr/local/bin/entrypoint.sh
EXPOSE 8080
HEALTHCHECK --interval=10s --timeout=3s --start-period=10s --retries=3 \
  CMD ["node", "-e", "fetch('http://127.0.0.1:' + (process.env.PORT || 8080) + '/health').then(r => process.exit(r.ok ? 0 : 1)).catch(() => process.exit(1))"]
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["node", "src/index.js"]
