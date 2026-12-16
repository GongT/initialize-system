# 个人使用systemd服务集合

Use systemd like a pro!

**注意：这里的内容仅供参考。里面的脚本仅限我自己使用，否则系统炸了别来找我（**

使用 PowerShell 7 或更高版本运行 `pwsh -File actions/linux-systemd.ps1` 安装单元，
运行 `pwsh -File actions/linux-systemd.ps1 --rm` 删除已安装的生成文件。
安装记录保存在 `/etc/systemd/custom-data.json` 的 `installed` 数组中；
状态文件不存在或没有 `installed` 字段时，会导入旧的 `last.lst`（如果存在）。
安装时会强制覆盖白名单中的 `containers.target` 和 `var-lib-machines.mount`；
卸载仍只删除带生成标记的文件。
安装 service 单元及其 override 时，会追加 `HELPERS_DIR` 环境变量，值为本仓库目录。
