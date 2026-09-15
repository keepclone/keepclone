#!/bin/sh
# Writes the one thing this image cannot know at build time: where the API
# is (`doc/architecture/deployment.md`). The built client fetches
# `config.json` once at start-up and prefills its server field from it, so
# one published image serves every deployment.
#
# The file is always written, even with nothing to put in it: an empty
# string is a client that asks the user to type an address, and a stale
# file left from an earlier start would be a client pointed at the wrong
# server.
set -eu

: "${KEEPCLONE_BACKEND_URL:=}"

cat > /usr/share/nginx/html/config.json <<EOF
{
  "backend_url": "${KEEPCLONE_BACKEND_URL}"
}
EOF
