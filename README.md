# IPAStore

一个极简的 iOS 应用: 订阅 AltStore 格式的应用源, 浏览并下载其中的 IPA, 然后交给
iDroid 完成安装。

>项目由GLM编写，修改自行fork，本仓库为自用

## 构建步骤

### 方式一 : 一键脚本打包给 iDroid

免签名、免开发者账号。在 macOS 上:

```bash
cd IPAStore
./scripts/make_ipa.sh
```


## 数据存储位置

- 订阅源列表与缓存: `Documents/Sources.plist`
- 安装登记: `Documents/IPARecords.plist`
- 下载暂存: `Documents/IPADownloads/`
- 安装收件箱: `Documents/InstallInbox/`
