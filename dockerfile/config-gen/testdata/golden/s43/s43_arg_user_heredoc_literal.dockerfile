FROM busybox AS sys
RUN echo "<<EOF"
ARG USER
FROM sys AS devel
RUN ["sh", "-c", "cat <<EOF"]
ARG USER="${USER_NAME}"
FROM sys AS runtime
RUN echo '<<"EOT"'
ARG USER
