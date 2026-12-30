FROM busybox AS devel-test
USER root
COPY x /y
USER "${USER}"
