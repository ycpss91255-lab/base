FROM busybox AS sys
RUN <<SCRIPT
ARG USER_NAME="user"
SCRIPT
ARG USER
FROM sys AS devel
RUN <<-EOT cat
	echo hi
	EOT
ARG USER="${USER_NAME}"
