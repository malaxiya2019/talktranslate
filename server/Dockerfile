FROM node:20-alpine

WORKDIR /app

COPY package.json package-lock.json ./
RUN npm ci --omit=dev

COPY index.js app.js data_store.js db.js sms.js ./
COPY migrations ./migrations

EXPOSE 3459

CMD ["node", "index.js"]
