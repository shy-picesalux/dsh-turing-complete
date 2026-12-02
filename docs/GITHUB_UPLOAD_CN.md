# 纯插件包上传 GitHub

解压本目录后，将目录内的全部内容上传到仓库根目录。GitHub 根目录应该直接看到：

```text
README.md
plugin/
game-patch/
examples/
docs/
.github/
```

网页操作：打开仓库，点击 **Add file → Upload files**，拖入上述内容，填写提交说明并提交。确认没有多套一层 `dsh-turing-complete-纯插件` 文件夹。

命令行操作：

```powershell
git clone https://github.com/shy-picesalux/dsh-turing-complete.git
cd dsh-turing-complete
# 将本发布包内的文件复制到当前目录，保留 .git 文件夹
git add .
git commit -m "release: plugin 0.3.2"
git push origin main
```

上传前确认没有 `.pck`、`.pck.orig`、`.exe`、`.dll`、`tcbridge`、日志或本机绝对路径。该包不含任何矩阵电路存档。
