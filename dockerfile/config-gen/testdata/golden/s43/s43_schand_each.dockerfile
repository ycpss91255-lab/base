FROM devel AS devel-test
COPY .base/dist/test/bats/smoke/shared/test_helper.bash /smoke_test/test_helper.bash
COPY .base/dist/test/bats/smoke/devel-test/script_help.bats /smoke_test/script_help.bats
