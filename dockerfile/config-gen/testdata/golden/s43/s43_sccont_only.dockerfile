FROM devel AS devel-test
COPY \
     .base/dist/test/bats/smoke/shared/test_helper.bash \
     /smoke_test/
