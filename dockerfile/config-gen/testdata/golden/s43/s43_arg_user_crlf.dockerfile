FROM busybox AS sys
ARG USER
RUN echo sys
ARG USER
RUN echo a
FROM busybox AS b
ARG USER="${USER_NAME}"
