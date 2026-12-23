#!/bin/sh
# Serves the signing helper's temporary AWS credentials on localhost, in the
# format of AWS_CONTAINER_CREDENTIALS_FULL_URI. Kopia's S3 library (minio-go)
# can fetch from such a URL, but reads neither the credentials file nor
# AWS_EC2_METADATA_SERVICE_ENDPOINT. Drop this once minio/minio-go#2388 ships.
set -u
source=${CREDENTIALS_FILE:-/aws/credentials}
www=/tmp/www
mkdir -p "$www"

field() { sed -n "s/^$1 = //p" "$source" 2>/dev/null; }

render() {
  id=$(field aws_access_key_id)
  secret=$(field aws_secret_access_key)
  token=$(field aws_session_token)
  # The helper rewrites the file in place: skip a half-written one
  [ -n "$id" ] && [ -n "$secret" ] && [ -n "$token" ] || return 1
  # A short expiry makes Kopia ask again and pick up rotated credentials. The
  # helper renews 5 minutes before the real expiry, so these stay valid.
  expiry=$(date -u -d "@$(($(date +%s) + 240))" +%Y-%m-%dT%H:%M:%SZ)
  printf '{"AccessKeyId":"%s","SecretAccessKey":"%s","Token":"%s","Expiration":"%s"}\n' \
    "$id" "$secret" "$token" "$expiry" >"$www/.new" && mv "$www/.new" "$www/credentials"
}

httpd -p 127.0.0.1:8080 -h "$www"
until render; do sleep 1; done
while :; do
  sleep 30
  render
done
