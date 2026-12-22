FROM busybox AS sys
RUN pip install --no-cache-dir -r "${CONFIG_DIR}"/pip/requirements.txt && \
    apt-get clean
RUN echo done
