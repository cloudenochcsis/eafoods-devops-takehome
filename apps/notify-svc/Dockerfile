# Build stage: install dev tools, then lint and test so a broken image never gets built
FROM node:24-alpine AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci
COPY . .
RUN npm run lint && npm test

# Final stage: no node_modules at all, the service has zero runtime dependencies
FROM node:24-alpine
WORKDIR /app
COPY --from=build /app/package.json /app/server.js ./
USER node
EXPOSE 3000
CMD ["node", "server.js"]
