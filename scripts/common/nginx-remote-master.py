#!/usr/bin/env python3
# Changes the nginx config written by scripts/oracle-finish-game.sh for a master that runs on another
# machine: the block that went to the local master (api-game) is passed on to it over TLS, its
# certificate checked, with this web server's key. The routes of the game servers are not reachable
# from the internet.
#
#   nginx-remote-master.py <nginx config> <remote-master.env> <port the local master had>
import re
import sys

path, settings_path, port = sys.argv[1:4]
settings = dict(line.strip().split("=", 1) for line in open(settings_path) if "=" in line and not line.startswith("#"))
block = """    location /srv/ { return 404; }
    location = /ws { return 404; }
    location /api/ { return 404; }
    location / {
        proxy_pass https://%(MASTER_ADDR)s:%(MASTER_PORT)s;
        proxy_http_version 1.1;
        proxy_ssl_trusted_certificate /etc/nginx/rysteria-master-ca.pem;
        proxy_ssl_verify on;
        proxy_ssl_server_name on;
        proxy_ssl_name %(MASTER_TLS_NAME)s;
        proxy_set_header Host $host;
        proxy_set_header Connection "";
        proxy_set_header X-Proxy-Key %(READ_KEY)s;
        proxy_set_header X-Server-Secret "";
    }
""" % settings

text = open(path).read()
parts = re.split(r"(?m)^(?=server \{)", text)
found = 0
for i, part in enumerate(parts):
    if "proxy_pass http://127.0.0.1:%s;" % port in part:
        start = part.index("    location / {")
        end = part.index("\n    }\n", start) + len("\n    }\n")
        parts[i] = part[:start] + block + part[end:]
        found += 1
if found != 1:
    sys.exit("expected one server block for the master, found %d" % found)
open(path, "w").write("".join(parts))
