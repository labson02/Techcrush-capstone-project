FROM node:20-alpine
WORKDIR /app
COPY package*.json ./
# After you run "npm install" once locally and commit package-lock.json, switch to: npm ci --omit=dev
RUN npm install --omit=dev --no-audit --no-fund
COPY server.js ./

# Version stamp: passed by CI (commit SHA). No secrets are set here.
ARG GIT_SHA=dev
ARG BUILD_TIME=unknown
ENV GIT_SHA=$GIT_SHA BUILD_TIME=$BUILD_TIME

USER node
EXPOSE 3000
HEALTHCHECK --interval=10s --timeout=3s --start-period=30s --retries=5 \
  CMD wget -qO- http://127.0.0.1:3000/api/health || exit 1
#Health check uses 127.0.0.1 instead of localhost due to 
CMD ["node", "server.js"]
