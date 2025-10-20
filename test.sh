#!/bin/bash
set -e

DOMAIN="$1"
BACKEND_IP="$2"
BACKEND_PORT="30120"

if [[ -z "$DOMAIN" || -z "$BACKEND_IP" ]]; then
  echo "Usage: $0 <domain> <backend_ip>"
  exit 1
fi

echo "Setting up FiveM proxy..."
echo "Domain: $DOMAIN"
echo "Backend: $BACKEND_IP:$BACKEND_PORT"

apt update
apt install -y nginx certbot python3-certbot-nginx curl gnupg ufw

# ---------------------------------------------------
# Install Envoy
# ---------------------------------------------------
echo "Installing Envoy Proxy..."
curl -sL 'https://getenvoy.io/gpg' | gpg --dearmor -o /usr/share/keyrings/getenvoy-keyring.gpg
echo "deb [signed-by=/usr/share/keyrings/getenvoy-keyring.gpg] https://getenvoy.io/deb/ stable main" > /etc/apt/sources.list.d/getenvoy.list
apt update
apt install -y getenvoy-envoy

# ---------------------------------------------------
# Configure nginx for HTTPS (443)
# ---------------------------------------------------
cat >/etc/nginx/sites-available/fivem.conf <<EOF
server {
    listen 80;
    server_name $DOMAIN;
    return 301 https://\$host\$request_uri;
}

server {
    listen 443 ssl;
    server_name $DOMAIN;

    ssl_certificate /etc/letsencrypt/live/$DOMAIN/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$DOMAIN/privkey.pem;

    location / {
        proxy_pass http://127.0.0.1:$BACKEND_PORT;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    }
}
EOF

ln -sf /etc/nginx/sites-available/fivem.conf /etc/nginx/sites-enabled/
nginx -t

# ---------------------------------------------------
# Obtain Let's Encrypt certificate
# ---------------------------------------------------
echo "Getting SSL certificate..."
certbot --nginx -d "$DOMAIN" --non-interactive --agree-tos -m admin@"$DOMAIN" || true
systemctl reload nginx

# ---------------------------------------------------
# Configure Envoy for UDP/TCP game traffic
# ---------------------------------------------------
mkdir -p /etc/envoy

cat >/etc/envoy/fivem.yaml <<EOF
static_resources:
  listeners:
  - name: fivem_game
    address:
      socket_address:
        address: 0.0.0.0
        port_value: $BACKEND_PORT
    listener_filters:
    - name: envoy.filters.udp_listener.udp_proxy
      typed_config:
        "@type": type.googleapis.com/envoy.extensions.filters.udp.udp_proxy.v3.UdpProxyConfig
        stat_prefix: fivem_udp
        cluster: fivem_backend
    filter_chains:
    - filters:
      - name: envoy.filters.network.tcp_proxy
        typed_config:
          "@type": type.googleapis.com/envoy.extensions.filters.network.tcp_proxy.v3.TcpProxy
          stat_prefix: fivem_tcp
          cluster: fivem_backend

  clusters:
  - name: fivem_backend
    type: STATIC
    connect_timeout: 1s
    load_assignment:
      cluster_name: fivem_backend
      endpoints:
      - lb_endpoints:
        - endpoint:
            address:
              socket_address:
                address: $BACKEND_IP
                port_value: $BACKEND_PORT
EOF

# ---------------------------------------------------
# Systemd service
# ---------------------------------------------------
cat >/etc/systemd/system/envoy.service <<EOF
[Unit]
Description=Envoy Proxy for FiveM
After=network.target

[Service]
ExecStart=/usr/bin/envoy -c /etc/envoy/fivem.yaml --log-level info
Restart=always
RestartSec=5
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable envoy
systemctl restart envoy

# ---------------------------------------------------
# Firewall rules
# ---------------------------------------------------
ufw allow 80/tcp
ufw allow 443/tcp
ufw allow 30120/tcp
ufw allow 30120/udp
ufw enable

echo "✅ FiveM proxy setup complete!"
echo "nginx is handling HTTPS on $DOMAIN"
echo "Envoy is proxying game traffic to $BACKEND_IP:$BACKEND_PORT"
