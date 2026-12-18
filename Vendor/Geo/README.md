# Nexora 规则快照

2026-12-16 从 [MetaCubeX/meta-rules-dat](https://github.com/MetaCubeX/meta-rules-dat/releases/tag/latest) 的公开发布版独立下载。使用 [country.mmdb](https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/country.mmdb) 和 [geosite.dat](https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geosite.dat)，前者按内核要求命名为 Country.mmdb。上游链接会随发布变化。

更新时同时核对并记录 GitHub 发布资产的 SHA-256 摘要。在本目录执行 `shasum -a 256 -c sha256` 验证两个文件。构建与测试均离线读取本目录。

仓库仅跟踪校验清单和说明。首次克隆后在项目根目录运行 `python3 Tools/Prepare.py --refresh-geo`，获取上游当前发布的两份规则，并更新本地清单。已有匹配快照时使用 `python3 Tools/Prepare.py` 即可保留现有版本。
