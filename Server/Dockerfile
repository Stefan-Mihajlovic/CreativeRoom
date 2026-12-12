FROM node:24-alpine
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev --ignore-scripts && mkdir /data && chown node:node /data
COPY server.js design.js public-access.js ./
COPY dashboard ./dashboard
USER node
ENV HOST=0.0.0.0 PORT=8787 CR_DATA=/data
EXPOSE 8787
CMD ["node", "server.js"]
