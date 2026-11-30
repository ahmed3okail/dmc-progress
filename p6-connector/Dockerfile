FROM node:22-slim
WORKDIR /app
COPY package.json ./
RUN npm install --omit=dev --no-audit --no-fund || true
COPY src ./src
# config.json and .env are mounted at run time, never baked into the image
CMD ["node", "--no-warnings", "src/cli.js", "sync"]
