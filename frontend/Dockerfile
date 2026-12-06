FROM nginx:1.27-alpine
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY index.html /usr/share/nginx/html/index.html

# Version stamp: passed by CI (commit SHA). Served at /version.json
ARG GIT_SHA=dev
ARG BUILD_TIME=unknown
RUN printf '{"service":"frontend","version":"%s","built_at":"%s"}\n' "$GIT_SHA" "$BUILD_TIME" > /usr/share/nginx/html/version.json

EXPOSE 80
HEALTHCHECK --interval=10s --timeout=3s --retries=3 CMD wget -qO- http://localhost/version.json || exit 1
