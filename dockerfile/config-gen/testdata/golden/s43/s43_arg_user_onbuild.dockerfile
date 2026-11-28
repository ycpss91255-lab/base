FROM busybox AS sys
ONBUILD ARG USER="${USER_NAME}"
onbuild arg USER
ONBUILD \
    ARG USER
