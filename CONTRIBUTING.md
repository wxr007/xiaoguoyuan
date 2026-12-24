# 参与开发

本仓库是应用的界面与 Go 运行时，不含任何站源。环境、构建和架构见 [DEVELOPMENT.md](DEVELOPMENT.md)。

## 界面与运行时

按 DEVELOPMENT.md 编译 Go 核心，再把示例模块 `native/module_example/jsexample` 放进数据目录的 `modules` 下，目录、分类、搜索和详情都能走通，播放会提示不可用。

提交 PR 时：

- 用户能感知的改动在 `CHANGELOG.md` 当前版本一节补一条。
- 界面改动不写单元测试，在 PR 里写清楚在哪个平台、哪个页面验证过。
- 不新增解释性代码注释，靠命名和模块边界表达意图。
- 不要提交 `android/app/src/main/jniLibs` 里的核心库。

本仓库不接受具体站点的代码，站源请做成独立的站源模块。

## 站源模块

站源是运行时加载的 JS 模块，社区模块仓库由 GitHub 账号 [zhao-zg](https://github.com/zhao-zg) 维护，一个仓库可发布多个模块（各自放在子目录里，索引条目的 `path` 指向该子目录）。写法见 DEVELOPMENT.md 的[站源模块](DEVELOPMENT.md#站源模块)，模板是 [zhao-zg/template](https://github.com/zhao-zg/template)，改进已有模块、新增模块和申请上架见 [zhao-zg/index](https://github.com/zhao-zg/index) 的规则。清单可声明 `category`（`drama` / `video` / `anime` / `comic` / `gallery` / `novel` / `live` / `audio` / `service` / `other`），模块页会按分类筛选与分组展示。模块接口为第 1 版，不兼容的改动会升级 `api` 版本号。

官方安装包只内置红果模块（代码不在本仓库），其他模块由用户在应用内的模块商店安装，或用 zip 手动安装。商店默认读取 [zhao-zg/index](https://github.com/zhao-zg/index) 的索引，也可在「模块 › 在线仓库」切换到其他索引仓库；社区模块按索引仓库的规则审核上架。模块的使用和分发责任由其作者和使用者承担。

自行出包时请设置环境变量 `PACKAGE_NAME` 为自己的包名，避免覆盖安装官方版本。

## 模块接口的改动

需要宿主提供新的接口或能力时，欢迎直接提 PR 到本仓库，并在 `CHANGELOG.md` 写明。
