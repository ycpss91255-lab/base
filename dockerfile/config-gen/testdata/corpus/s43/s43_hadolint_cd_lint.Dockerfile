RUN cd /lint && hadolint Dockerfile
RUN echo "hadolint ignore=DL3059"
  RUN  cd  /lint  &&  hadolint Dockerfile && cd / && ls
