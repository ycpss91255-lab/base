FROM busybox AS sys
ARG US\
ER
FROM sys AS devel
AR\
G USER="${USER_NAME}"
FROM sys AS runtime
ARG US\  
# a comment the parser drops
ER
FROM sys AS test
ARG A=x\\
ARG US\
ER
