#!/usr/bin/env bash
# Deploy your own Ringme relay to your Cloudflare account (free tier).
set -euo pipefail
cd "$(dirname "$0")"
npx wrangler login
npx wrangler deploy
echo
echo "Done! Your relay URL is printed above, e.g."
echo "  https://ringme-relay.<your-subdomain>.workers.dev"
echo "In the Ringme app paste it as: wss://ringme-relay.<your-subdomain>.workers.dev"
