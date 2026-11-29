FROM busybox AS sys
ARG CONFIG_SRC="myconfig"
COPY "${CONFIG_SRC}" "${CONFIG_DIR}"
# Setup pip packages
RUN PIP_BREAK_SYSTEM_PACKAGES=1 pip install --no-cache-dir -r "${CONFIG_DIR}"/pip/requirements.txt
RUN echo done
