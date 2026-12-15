# nixpkgs nginx: the kiosk on :80 and Mainsail's static files on :8001, both
# reverse-proxying API/websocket traffic through to Moonraker
# (modules/moonraker.nix) and the deck camera.
{ pkgs, ... }:
let
  # Moonraker's API and the deck camera, served on both ports.
  moonrakerAndCamera = ''
    location ~ ^/(websocket|server|api|access|machine|printer)(/|$) {
      proxy_pass http://127.0.0.1:7125;
      proxy_http_version 1.1;
      proxy_set_header Upgrade $http_upgrade;
      proxy_set_header Connection $connection_upgrade;
      proxy_set_header Host $http_host;
      proxy_set_header X-Real-IP $remote_addr;
      proxy_read_timeout 600s;
    }
    # Deck camera (modules/webcam.nix). Buffering off, or nginx holds
    # MJPEG frames back and the stream stutters. The trailing slash keeps
    # the kiosk's own GET /webcam route on the kiosk.
    location /webcam/ {
      proxy_pass http://127.0.0.1:8080/;
      proxy_buffering off;
      proxy_read_timeout 600s;
    }
  '';
  nginxConf = pkgs.writeText "mainsail-nginx.conf" ''
    daemon off;
    worker_processes 1;
    error_log stderr;
    pid /run/mainsail-nginx.pid;
    events { worker_connections 128; }
    http {
      include ${pkgs.nginx}/conf/mime.types;
      client_body_temp_path /var/cache/mainsail-nginx;
      proxy_temp_path       /var/cache/mainsail-nginx;
      fastcgi_temp_path     /var/cache/mainsail-nginx;
      uwsgi_temp_path       /var/cache/mainsail-nginx;
      scgi_temp_path        /var/cache/mainsail-nginx;
      access_log off;
      map $http_upgrade $connection_upgrade {
        default upgrade;
        ""      close;
      }
      # Kiosk on :80, the rig's main page (cb1-autopipette#149). The kiosk
      # itself binds 127.0.0.1:8000 (ADR-0002); Host is passed with its port
      # so its host and origin checks see what the browser used.
      server {
        listen 80 default_server;
        client_max_body_size 512M;
        location / {
          proxy_pass http://127.0.0.1:8000;
          proxy_http_version 1.1;
          proxy_set_header Upgrade $http_upgrade;
          proxy_set_header Connection $connection_upgrade;
          proxy_set_header Host $http_host;
          proxy_read_timeout 600s;
        }
        # The kiosk's own GET /webcam (no slash). Without this exact match
        # nginx answers it with a 301 to the camera's /webcam/ location.
        location = /webcam {
          proxy_pass http://127.0.0.1:8000;
          proxy_set_header Host $http_host;
        }
        # tapd --local-connect reaches Moonraker at ws://localhost/websocket.
        ${moonrakerAndCamera}
      }
      # Mainsail on :8001.
      server {
        listen 8001;
        root ${pkgs.mainsail}/share/mainsail;
        index index.html;
        client_max_body_size 512M;
        location / {
          try_files $uri $uri/ /index.html;
        }
        ${moonrakerAndCamera}
      }
    }
  '';
in
{
  config = {
    systemd.services.mainsail-nginx = {
      description = "nginx serving the kiosk on :80 and Mainsail on :8001";
      wantedBy = [ "multi-user.target" ];
      after = [ "network.target" ];
      # /var/log/nginx: nginx's actual error logging goes to stderr (see
      # error_log stderr above, captured by the journal) -- but nginx
      # still tries to open its compile-time-default error log path
      # (/var/log/nginx/error.log) during its pre-config bootstrap phase,
      # before it's even read our -c config file. Missing dir -> a
      # harmless "[alert] could not open error log file" on every start.
      preStart = "mkdir -p /var/cache/mainsail-nginx /var/log/nginx";
      serviceConfig = {
        ExecStart = "${pkgs.nginx}/bin/nginx -c ${nginxConf}";
        Restart = "always";
        RestartSec = 5;
      };
    };
  };
}
