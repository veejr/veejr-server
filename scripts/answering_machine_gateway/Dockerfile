FROM cloudflare/cloudflared:latest AS tunnel
FROM node:22-bookworm
COPY --from=tunnel /usr/local/bin/cloudflared /usr/local/bin/cloudflared
USER node
ENTRYPOINT ["node", "/gateway.mjs"]
