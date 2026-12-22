FROM busybox AS sys
ARG OTHER="a\" b" USER="${USER_NAME}"
FROM sys AS devel
ARG OTHER='a\' USER
