FROM bats/bats:1.13.0 AS bats-helper
FROM alpine:3.23 AS lint-tools
SHELL ["/bin/ash", "-o", "pipefail", "-c"]
