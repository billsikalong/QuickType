# QuickType 港澳速成

為 iPhone 製作的港澳速成鍵盤。提供離線速成選字、常用字排序、港澳用詞聯想、繁簡輸出、英文鍵盤及選用的粵語雲端聽寫。

## 使用畫面

| 速成鍵盤 | 粵語聽寫 |
| --- | --- |
| <img src="docs/screenshots/simplex-keyboard.png" width="250" alt="在備忘錄使用速成鍵盤選字"> | <img src="docs/screenshots/cantonese-dictation.png" width="250" alt="在備忘錄使用粵語聽寫並預覽辨識文字"> |

## 安裝到 iPhone

需要 Xcode、Python 3，以及搭載 iOS 16 或以上的 iPhone。

1. 下載或複製此倉庫，在專案根目錄執行以下指令，取得 OpenVanilla 1.8.2 的碼表。

   ```sh
   mkdir -p Data
   curl -fL https://raw.githubusercontent.com/openvanilla/openvanilla/1.8.2/Source/Mac/MacDataTables/simplex.cin -o Data/simplex.cin
   curl -fL https://raw.githubusercontent.com/openvanilla/openvanilla/1.8.2/DataTables/associated-phrases.cin -o Data/associated-phrases.cin
   ```

2. 在 Xcode 開啟 `QuickType.xcodeproj`。在 **Signing & Capabilities** 為 `QuickType` 和 `QuickKeyboard` 選擇同一個 Team。若 Bundle Identifier 已被佔用，請為兩個 target 改用自己的識別碼，並讓鍵盤的識別碼以主 App 的識別碼加句點開頭。若要改用自己的鑰匙圈共享群組，請同步更新 `QuickType.entitlements`、`App/Info.plist` 和 `Keyboard/Info.plist`。首次建置會解析 KeyboardKit 8.9.6。
3. 選擇 `QuickType` scheme，建置並安裝到 iPhone。
4. 在 iPhone 前往 **設定 → 一般 → 鍵盤 → 鍵盤 → 新增鍵盤**，加入 QuickType。輸入時長按地球鍵切換。離線速成可在關閉「允許完全取用」時使用。

在 QuickType 內，點右上角的 `繁`、`簡`、`EN` 或咪高峰切換輸入方式。有候選字時，點雙箭嘴圖示打開選單。簡體模式沿用速成碼表，候選字顯示及上字會自動轉為簡體。

## 接入千問 ASR

QuickType 使用阿里雲百煉華北 2（北京）的 `qwen-audio-3.1-asr-flash-streaming` 模型辨識粵語。每位使用者可在百煉自行建立 API Key。[模型文件](https://help.aliyun.com/zh/model-studio/qwen-audio-3-1-asr-flash-streaming)

### 在百煉建立 API Key

1. 開啟百煉的語音體驗頁，登入自己的阿里雲帳號，確認地域為 **華北 2（北京）**。首次使用時，按控制台提示開通百煉服務。[百煉語音體驗入口](https://bailian.console.aliyun.com/cn-beijing/model/experience/voice)
2. 進入「業務空間管理」，複製要使用的 **Workspace ID**。可使用預設業務空間。[北京業務空間管理](https://bailian.console.aliyun.com/cn-beijing?tab=globalset) · [Workspace ID 官方教學](https://help.aliyun.com/zh/model-studio/obtain-the-app-id-and-workspace-id)
3. 開啟「API Key」管理頁，確認仍在北京地域，點「创建 API Key」，選擇上一步的同一個業務空間，確認後複製金鑰。如果你的帳號無法建立金鑰，請由該空間的管理員建立或授權。[API Key 管理](https://bailian.console.aliyun.com/?apiKey=1) · [建立 API Key 官方教學](https://help.aliyun.com/zh/model-studio/get-api-key)

### 在 QuickType 設定及測試

1. 在 iPhone 開啟 QuickType，找到「阿里雲 Model Studio · 北京」，填入自己的 **Workspace ID** 和 **API Key**，再點「儲存至鑰匙圈」。兩欄預設留空。請把金鑰保存在自己的裝置，勿貼到 GitHub 或截圖中。
2. 在「粵語辨識測試」點內置錄音按鈕 **測試「唔該，我想去氹仔碼頭」**，確認試打欄出現辨識文字。也可以匯入 16 kHz 單聲道 WAV，或授權主 App 使用咪高峰。
3. 主 App 測試成功後，到 iOS 的 QuickType 鍵盤設定開啟「允許完全取用」，再到備忘錄切換至 QuickType。點咪高峰開啟語音介面，按住「按住說話」錄音，放手後上字。鍵盤內的收音受 iOS 限制，屬實驗功能。[Apple 自訂鍵盤文件](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/CustomKeyboard.html)

如果連線或驗證失敗，先確認 Workspace ID 與 API Key 同屬北京的同一個業務空間，並確認金鑰或子空間已獲該模型的呼叫權限。[北京接入資訊](https://help.aliyun.com/zh/model-studio/beijing-access-information)

速成查碼和候選排序在裝置上執行。開啟語音介面時，QuickType 會先連接百煉北京端點。按住說話才會啟動咪高峰並串流音訊。主 App 的錄音測試會傳送所選音訊。[阿里雲串流辨識文件](https://www.alibabacloud.com/help/en/model-studio/qwen-audio-asr-streaming-server-events)

## 執行核心測試

先取得上面的兩份碼表，再從專案根目錄執行。

```sh
test_dir="$(mktemp -d)"
python3 Tools/index.py "$test_dir/Simplex.plist"
swiftc Core/Simplex.swift Tests/main.swift -o "$test_dir/quicktype-tests"
"$test_dir/quicktype-tests" "$test_dir/Simplex.plist"
```

這組測試涵蓋查碼、刪字、候選排序的持久化，以及「氹仔」和「港鐵站」等聯想。真機驗收可在飛行模式下試打，再於連網狀態分別測試主 App 和鍵盤的聽寫、停止及取消。

## 碼表來源

速成及聯想碼表由 OpenVanilla 1.8.2 提供。速成碼表原標頭記載由 yylin 和 b6s 根據 opendesktop.org.tw 的資料整理。請從上游取得這兩份檔案；OpenVanilla 的授權文件指示各碼表的條款須按個別檔案查閱。QuickType 在建置時產生唯讀索引，並優先顯示 `Data/Phrases.txt` 的港澳用詞。[OpenVanilla 1.8.2](https://github.com/openvanilla/openvanilla/releases/tag/1.8.2) · [上游授權文件](https://github.com/openvanilla/openvanilla/blob/1.8.2/LICENSE.txt)
