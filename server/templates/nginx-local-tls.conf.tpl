worker_processes 1;
pid /run/svp-local-tls/nginx.pid;
error_log stderr crit;

events {
    worker_connections 256;
}

http {
    access_log off;
    server_tokens off;
    client_body_temp_path /run/svp-local-tls/client;
    proxy_temp_path /run/svp-local-tls/proxy;
    fastcgi_temp_path /run/svp-local-tls/fastcgi;
    uwsgi_temp_path /run/svp-local-tls/uwsgi;
    scgi_temp_path /run/svp-local-tls/scgi;
    client_header_timeout 5s;
    client_body_timeout 5s;
    send_timeout 5s;
    keepalive_timeout 0;
    ssl_session_tickets off;

    server {
        listen 127.0.0.1:@LOCAL_TLS_PORT@ ssl default_server;
        http2 on;
        server_name _;
        ssl_protocols TLSv1.3;
        ssl_certificate /etc/svp-local-tls/server.pem;
        ssl_certificate_key /etc/svp-local-tls/server.key;
        return 404;
    }
}
