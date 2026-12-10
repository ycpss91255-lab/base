FROM devel AS devel-test
COPY .base/test/smoke/test_helper.bash \
     .base/test/smoke/retired.bats \
     /smoke_test/
