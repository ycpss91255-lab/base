# tool-pin: ignore -- fixture bytes for the hadolint DL3007 migration, never built (base#2342)
FROM alpine:3.19 AS lint-tools
SHELL ["/bin/ash", "-o", "pipefail", "-c"]
