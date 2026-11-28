FROM busybox AS sys
ARG USER=""
ARG USER=''
ARG USER="   "
ARG USER="  spaced  "
ARG USER=first USER=second
ARG USER="${OTHER:-fallback}"
ARG USER=
ARG USER="" USER="${USER_NAME}"
ARG USER="${USER_NAME}"
ARG USER="" OTHER="unterminated
