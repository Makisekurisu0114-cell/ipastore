<div align="center">

<img src="IPAStore/ipastore.icon/Assets/ipastore.svg" width="120" alt="ipastore">
</div>

# IPAStore

一个极简的 iOS 应用: 订阅 AltStore 格式的应用源, 浏览并下载其中的 IPA, 然后交给
iDroid 完成安装。

>项目由GLM编写，修改自行fork，本仓库为自用

https://github.com/user-attachments/assets/ebe8d1d3-eef3-43f3-93ff-eeac7903509d

## 构建步骤

免签名、免开发者账号。在 macOS 上:

```bash
cd IPAStore
./scripts/make_ipa.sh
```


## 数据存储位置

- 订阅源列表与缓存: `Documents/Sources.plist`
- 已下载登记: `Documents/IPARecords.plist`
- 下载暂存: `Documents/IPADownloads/`
- IPA 归档: `Documents/InstallInbox/`
