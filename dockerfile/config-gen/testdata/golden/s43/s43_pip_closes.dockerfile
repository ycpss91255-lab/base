FROM busybox AS sys
RUN apt-get update && \
    pip install --no-cache-dir -r "${CONFIG_DIR}"/pip/requirements.txt
RUN echo done
