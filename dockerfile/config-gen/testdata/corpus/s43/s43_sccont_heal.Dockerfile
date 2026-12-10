FROM devel AS devel-test
COPY .base/test/smoke/test_helper.bash \
     .base/test/smoke/script_help.bats \
     /smoke_test/
