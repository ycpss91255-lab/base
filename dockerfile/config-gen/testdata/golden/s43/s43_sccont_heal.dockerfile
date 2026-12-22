FROM devel AS devel-test
COPY .base/dist/test/bats/smoke/shared/test_helper.bash \
     .base/dist/test/bats/smoke/devel-test/script_help.bats \
     /smoke_test/
