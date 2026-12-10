FROM busybox AS sys
ARG USER
FROM sys AS devel
ARG \
    USER
FROM sys AS runtime
ARG USER="${USER_NAME}"
