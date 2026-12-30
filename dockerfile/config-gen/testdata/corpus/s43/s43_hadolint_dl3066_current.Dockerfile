FROM busybox AS devel-test
# hadolint ignore=DL3066
USER root
COPY x /y
USER "${USER}"
# hadolint ignore=DL3002,DL3066
USER root
