FROM devel AS devel-test
COPY .base/dist/test/bats/smoke/shared/test_helper.bash \
     .base/test/smoke/retired.bats \
     /smoke_test/
