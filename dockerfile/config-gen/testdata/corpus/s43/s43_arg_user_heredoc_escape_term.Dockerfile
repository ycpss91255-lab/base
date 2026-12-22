FROM busybox AS sys
RUN <<'END\'
echo hello
END\
ARG US\
ER
