FROM busybox AS sys
ARG A="a\"b\"c" USER="${USER_NAME}"
FROM sys AS devel
ARG A="a\"b\"c" USER
RUN echo devel
