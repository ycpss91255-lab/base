FROM ubuntu:22.04 AS sys
ARG USER="dq-name"
ARG USER
FROM sys AS a
ARG USER=plain-name
FROM sys AS b
ARG USER='sq-name'
FROM sys AS c
ARG USER_GROUP="g" USER="multi-name"
