FROM busybox AS sys
RUN <<1
echo body
1
ARG USER
