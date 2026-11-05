#!/bin/bash
# Mango 一键验证：构建 + 单测，完整日志落盘 /tmp/mango-test.log
set -u
cd "$(dirname "$0")/.." || exit 2

echo "== swift build =="
swift build --disable-sandbox
BUILD=$?
echo "build exit: $BUILD"

echo "== swift test =="
swift test --disable-sandbox > /tmp/mango-test.log 2>&1
TEST=$?
echo "test exit: $TEST"

echo "== 测试结果摘要 =="
grep -E "Executed|passed|failed" /tmp/mango-test.log | tail -12
echo "== 失败断言（如有） =="
grep -A3 "XCTAssert" /tmp/mango-test.log | head -40
