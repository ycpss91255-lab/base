# hadolint ignore=DL3003
RUN cd /lint && hadolint Dockerfile
RUN echo "hadolint ignore=DL3059"
  # hadolint ignore=DL3003
  RUN  cd  /lint  &&  hadolint Dockerfile && cd / && ls
