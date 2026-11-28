FROM busybox AS sys
ARG USER="a b"
ARG USER='　x '
ARG USER="c d"
ARG OTHER=1 \
  USER="e　f"
