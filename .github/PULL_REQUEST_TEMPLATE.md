# 请先开 issue 讨论 / Please open an issue first

这个仓库目前 **0 PR**，所有改动都是单人审的。直接推 PR 大概率会因上下文不足被关掉。
**先开一个 issue 把「改什么、为什么」讨论一轮**，成本低得多。

This repository has **0 pull requests** so far and every change is reviewed by one person.
Opening an issue to agree on *what* and *why* first is far cheaper than a PR that gets closed.

---

**请在 PR 里补上：**

- [ ] 对应的 issue 编号（**没有的话先开 issue**）
- [ ] 改动的**动机**——不只是「改了什么」
- [ ] `bash Scripts/verify.sh` 结果：**0 警告 + 174 测试全绿**（CI 会再验一遍）
- [ ] 界面改动的**前后截图**
- [ ] ⚠️ **确认没有把监听端口绑到 `0.0.0.0`**（VNC / adb / 文件服务器必须是 `127.0.0.1`）
- [ ] 确认**没有捆绑 APK / ROM / Google 系统镜像 / 金手指**
- [ ] 确认**没有引入第三方 Swift 依赖**（当前零三方）
- [ ] 确认**没有把未实现的功能写成已实现**（Demo 核心 / 模板盘无分发 / 自动更新未接通）
- [ ] 新增文案与仓库现状一致（目前中文硬编码，无 `Localizable.strings`）
- [ ] 没有硬编码绝对路径；产物不在仓库内

小改动（错别字、修 warning、补充注释）可以直接推，不用开 issue。
