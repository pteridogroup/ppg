# Docker route: lookup.js needs only Node >= 18 and outbound HTTPS (no browser, no extra packages).
# Build once:  docker build -t rhakhis-lookup -f scripts/Dockerfile scripts/
# Run:         scripts/rhakhis-docker --server live wfo-0001226953
FROM node:20-slim
WORKDIR /app
COPY lookup.js /app/lookup.js
USER node
ENTRYPOINT ["node", "/app/lookup.js"]
