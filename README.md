# BLEProxLock

Mac から離れるたびに手でロックし、戻るたびにパスワードを打つ手間を減らすメニューバーアプリです。いつも持ち歩く iPhone などの Bluetooth LE の電波の強さ(RSSI)を 0.25 秒ごとに読み、端末が離れると Mac をロックし、近づくと解除します。家など登録した場所では自動ロックを止められます。

ふだんの流れ:

1. 席を立つ → iPhone の電波が「ロックRSSI」より弱い状態が「ロック遅延」の秒数続く → Mac がロックされます。
2. 戻る → 電波が「解除RSSI」より強くなる → キーチェーンのパスワードでロック画面を解除します(パスワードを登録した場合)。
3. メニューバーのアイコンを開くと、今ロックされる状態か、なぜそうなのか(例: 「家」にいるため停止中)が一行目に出ます。

## 機能

- 複数の端末を登録できます。端末ごとに役割を選べます。
  - **必須**: この端末が近くにいないとロック側になります(通常は iPhone)。
  - **グループ**: 必須の端末と組み合わせて判定します(例: Apple Watch)。
  - **無視**: 判定に使いません。
- 場所プロファイル: 接続中のルーターの MAC アドレスで場所を見分け、場所ごとに「自動ロックしない / 自動ロックする / 早めにロック(少し離れただけでロックし、すぐ近くで解除)」を選べます(例: 家では自動ロックしない)。
- 自動ロック・自動解除(「離れたとき」「近づいたとき」の動作を設定できます)。
- 「手動でロックしたときは自動で解除しない」設定: 今すぐロックや Control+Command+Q のロックは、端末が近づいても解除しません(既定はオフ)。
- メディアの一時停止・再開: 離れたときに再生中のメディアを止め、戻ったときにアプリが止めたものだけ再開するオプションがあります(macOS 14 以降。macOS 13 ではメディアに触れません)。
- 表示言語: 日本語・English・简体中文・繁體中文・한국어・Español・Français・Deutsch(「一般」タブの「言語 / Language」で切り替え。既定はシステムに合わせる)。

## 動作環境

- macOS 13 以降(macOS 14 以降を推奨)
- Bluetooth LE を使う端末(iPhone、Apple Watch など)

## インストール

1. [Releases](https://github.com/uyuk216/BLEProxLock/releases) から `BLEProxLock-<バージョン>.zip` をダウンロードして展開します(同じページの `.sha256` で `shasum -a 256 -c` による確認もできます)。
2. `BLEProxLock.app` を「アプリケーション」フォルダ(`/Applications`)に移動します。アップデートはアプリのある場所を置き換えるので、ダウンロードフォルダのままにしないでください。
3. このアプリは公証(notarization)されていないため、初回は「開けません」と表示されます。システム設定 →「プライバシーとセキュリティ」を開き、下のほうにある BLEProxLock の「このまま開く」を押してから、もう一度開いてください。または次を実行します。

   ```sh
   xattr -dr com.apple.quarantine /Applications/BLEProxLock.app
   ```

## アップデート

- アプリが起動して 10 秒後と、その後 24 時間ごとに GitHub Releases の最新版を確認します(「一般」→「アップデートを自動で確認」でオフにできます)。メニューの「アップデートを確認…」でいつでも確認できます。
- 新しいバージョンがあると、リリースノートと「インストールして再起動」「あとで」「このバージョンをスキップ」が出ます。
- インストール前に、zip の SHA-256 が公開された `.sha256` と一致すること、中のアプリの署名がいま動いているアプリと同じ証明書であること、バンドル ID が同じであることを確かめます。どれかが違えばインストールしません。
- 画面がロック中(自動解除の途中を含む)は置き換えず、ロックが解除されてから行います。
- 自動での確認中にネットワークにつながらない場合は何も表示しません(手動の確認ではメッセージを出します)。
- リリースは毎回同じ自己署名証明書「BLEProxLock Release」で署名しているため、アップデートしても Bluetooth・アクセシビリティの許可はそのまま残ります。

## 許可が必要なもの

- **Bluetooth**: 端末の電波の強さを読むために使います。
- **アクセシビリティ**: ロック画面にパスワードを入力して解除するために使います。
- **ローカルネットワーク**: ルーターを見分けて場所を判定するために使います。

Releases の配布版は同じ証明書で署名しているので、アップデートしても許可は残ります。自分でビルドした署名なし(ad-hoc)のアプリは、作り直すたびに許可がリセットされることがあります(アプリ内アップデートも、署名が一致しないため使えません)。

## セットアップ

1. メニューバーのアイコンから設定を開きます。
2. 近くにある端末を一覧から選んで登録し、役割(必須 / グループ / 無視)を決めます。
3. 「一般」→「ログインパスワード」→「登録」で、Mac のログインパスワードを登録します(自動解除を使う場合)。
4. 家などで自動ロックを止めたい場合は、その場所で「この場所を登録」を押します。
5. 「離れたとき」「近づいたとき」の動作やメディアの扱いを選びます。

## 解除のしくみとセキュリティ上の注意

- ログインパスワードは macOS のキーチェーンに保存され、解除のときにロック画面へキー入力で入力されます。
- **端末を持った人が Mac の近くにいれば、その人は解除できてしまいます。** 端末を盗まれた、または貸した場合も同様です。
- FileVault の代わりにはなりません。再起動直後の解除や、ディスクの暗号化は守りません。
- 電波の強さは環境で揺れるため、誤ってロックされたり、解除されなかったりすることがあります。重要な環境では、自動解除を使わず自動ロックだけにすることを検討してください。

## 既知の制限

- メディアの再生状態(MediaRemote)は OS に伏せられているため、再生中かどうかは推測(ヒューリスティック: いずれかのアプリが音声を出力中か)で判定します。判定できないとき(macOS 13 など)は停止も再開もしません。
- BLE の RSSI はノイズが大きく、端末の向き・ポケット・壁で値が変わります。

## 診断ログ

通常はログを書きません。調べたいときだけ、次で有効にします(アプリを再起動)。

```sh
defaults write local.bleproxlock.app DiagnosticLogging -bool true
```

`~/Library/Logs/BLEProxLock.log` に、状態の変化とルーター取得の経過が書かれます。端末の名前・ID、ルーターの IP・MAC は短いハッシュに置き換え、パスワードは書きません。ファイルは本人のみ読み書き可(0600)で、1 MB を超えると `BLEProxLock.log.1` に退避します。無効にするには `defaults delete local.bleproxlock.app DiagnosticLogging` を実行します。

## ソースからビルド

```sh
bash scripts/build-app.sh      # build/BLEProxLock.app(SIGN_IDENTITY を指定すると、そのIDで署名)
bash scripts/package-release.sh  # dist/ に zip と SHA-256(universal)
swift test
```

`SIGN_IDENTITY` を省略すると ad-hoc 署名になります。

### リリース(メンテナー向け)

1. 署名用の証明書を一度だけ作ります(リポジトリの外のフォルダを指定): `bash scripts/make-signing-cert.sh ~/secure/bleproxlock-signing`。表示される手順で、`.p12` を GitHub の Secrets `SIGNING_P12_BASE64` / `SIGNING_P12_PASSWORD` に登録します。証明書をなくすと、次のリリースからは署名が変わり、利用者は手動で入れ直して許可もやり直しになります。
2. `git tag v1.2.3 && git push origin v1.2.3` で、GitHub Actions がテスト → `VERSION` をタグの値に設定 →「BLEProxLock Release」で署名 → `BLEProxLock-1.2.3.zip` と `.sha256` をリリースに添付(リリースノートは自動生成)します。タグ以外のビルドは ad-hoc 署名です。

## お問い合わせ


- メール: uyudev.app@gmail.com
- 不具合の報告・要望: https://github.com/uyuk216/BLEProxLock/issues

使い方はアプリの設定 →「説明書」タブ(メニューの「説明書…」)でも読めます。

## アプリアイコン

`Resources/AppIcon.icns` は `swift scripts/make-icon.swift Resources` で生成したものです(単色の角丸四角に白い錠前と電波)(作り直すと `Resources/AppIcon.iconset` もできますが、不要なら消してください)。

## ライセンス

MIT License(`LICENSE` を参照)。

---

## English

BLEProxLock is a macOS menu-bar app that locks and unlocks your Mac based on the BLE signal strength (RSSI) of your iPhone or other devices.

- Features: multiple devices with roles (required / group / ignored), place profiles by router MAC address (e.g. suspend auto-lock at home), automatic lock and unlock, optional media pause/resume.
- Requirements: macOS 13+ (macOS 14+ recommended).
- Install: download the zip from Releases and move the app to /Applications. It is not notarized: on first launch open System Settings → Privacy & Security and click "Open Anyway", or run `xattr -dr com.apple.quarantine /Applications/BLEProxLock.app`.
- Updates: the app checks GitHub Releases 10 s after launch and every 24 h (toggle in General; menu "Check for Updates…"). It verifies the SHA-256, bundle ID and that the new build is signed with the same certificate before replacing itself, and never replaces itself while the screen is locked. Releases are signed with the same self-signed certificate, so Bluetooth/Accessibility permissions persist across updates.
- Permissions: Bluetooth, Accessibility, Local Network.
- Security: the login password is stored in the Keychain and typed into the lock screen. Anyone holding your phone near the Mac can unlock it. This is not a substitute for FileVault.
- Limitations: media playback state is withheld by the OS (heuristic detection); BLE RSSI is noisy.
- Diagnostics: off by default; enable with `defaults write local.bleproxlock.app DiagnosticLogging -bool true` (log at `~/Library/Logs/BLEProxLock.log`).
- Build: `bash scripts/build-app.sh` (optional `SIGN_IDENTITY`), `bash scripts/package-release.sh`.
- Contact: uyudev.app@gmail.com · Issues: https://github.com/uyuk216/BLEProxLock/issues
- License: MIT.
