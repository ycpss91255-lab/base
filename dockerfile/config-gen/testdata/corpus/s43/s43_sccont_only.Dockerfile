FROM devel AS devel-test
COPY \
     .base/test/smoke/test_helper.bash \
     /smoke_test/
