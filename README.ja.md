# OvalLSP — Ruby Semantic LSP

[English README](README.md) ·
[公式サイト](https://teruzvxght.github.io/OvalLSP/ja/)

> **開発途中のプロジェクトです。** 現在、開発者自身が調査・修正作業を
> 継続的に行っている段階のため、**外部からのissue提案・Pull Requestは
> 現在受け付けていません**。PRチェックが後回しになり、開発者側で
> 進行中の修正と内容が重複してしまう可能性があるためです。外部からの
> 貢献の受け入れ再開は 1.0.0 の対応事項です(register の 024.R10)。

Ruby/Rails向けセマンティック言語サーバーのmonorepo。設計の背景と全体方針は
[`docs/design/README.md`](docs/design/README.md)(日本語、内部設計文書) を参照。

## Layout

- `core/` — Ruby製Core Language Server (`ovallsp`)。LSP 3.17をstdio/Content-Length framingで実装。
- `vscode/` — VS Code拡張 (TypeScript)。workspace folderごとに `core/bin/ovallsp --stdio` を起動する薄いLSPクライアント。
- `docs/design/` — 設計文書一式（PRD、architecture、ADR、実装タスク。日本語のみ、実装時の内部設計ログ）。
- `docs/design/docs/12-release-and-support.md` — 利用者向けリリースドキュメント
  (Installation、Security model、Configuration、Troubleshooting等。日本語)。
- `docs/SUPPORT_MATRIX.ja.md` / `docs/RELEASE_CHECKLIST.md` — 対応環境と1.0
  リリースチェックリスト。

## 機能・環境マトリクス

「どの機能か」と「どの環境か」の2軸です。

| | 意味 |
|---|---|
| ✅ | その環境でend-to-endに検証済み。壊れればテストが落ちる |
| ⚠️ | 動く可能性は高い(エンジンの多くは環境非依存)が、検証していないため何も保証しない |
| バージョン | 未実装。実装予定のリリース。⚠️と併記されている場合は、そのリリースで実装予定だが、その環境では依然として未検証という意味 |

以下はすべて公開している成果物、すなわち **darwin-arm64 のみ**が前提です。
Windows・Linux・Intel macOS 向けのVSIXは公開していません。それらをプラット
フォームごとに検証して公開することが、1.0.0の条件です(024.R4)。

| 機能 | Rails・信頼済み | Rails・未信頼 | 素のRuby(Railsなし) |
|---|---|---|---|
| Coreが起動し、ready状態に到達する | ✅ | ⚠️ | ⚠️ 1.0.0 |
| ウィンドウを閉じた後にプロセスが残らない | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Hover: リテラル・コンストラクタ・ローカル変数 | ✅ | ⚠️ | ⚠️ 1.0.0 |
| Hover: Active Recordのファインダ | ✅ | ⚠️ | ― |
| Hover: ビュー内の`@ivar`(アクション由来) | ✅ | ⚠️ | ― |
| 補完: 標準ライブラリ(RBS) | ✅ | ⚠️ | ⚠️ 1.0.0 |
| 補完: ワークスペースのインスタンスメソッド | ✅ | ⚠️ | ⚠️ 1.0.0 |
| 補完: ワークスペースのシングルトンメソッド | ✅ | ⚠️ | ⚠️ 1.0.0 |
| 補完: `self.` の後 | ✅ | ⚠️ | ⚠️ 1.0.0 |
| 補完: モデルのカラム・関連 | ✅ | ✅ | ― |
| 補完: Active Recordのインスタンスapi | ✅ | ⚠️ | ― |
| 補完: Active Recordのクラスapi | ✅ | ⚠️ | ― |
| 補完: ルートヘルパー | ✅ | ―(Runtime Agentなし) | ― |
| 識別子を打ち始めた時点での補完 — 宣言済みクラス、スコープ内のローカル変数、その位置で呼べるメソッド | ✅ | ⚠️ | ⚠️ 1.0.0 |
| 補完がタブストップ付きの呼び出し雛形を挿入する | ✅ | ⚠️ | ⚠️ 1.0.0 |
| メソッドのhoverに引数を表示する | ✅ | ⚠️ | ⚠️ 1.0.0 |
| 定義へ移動: ワークスペースのメソッド | ✅ | ⚠️ | ⚠️ 1.0.0 |
| 定義へ移動: モデルのカラム・関連 | ✅ | ⚠️ | ― |
| 定義へ移動: 標準ライブラリ(RBSへ) | ✅ | ⚠️ | ⚠️ 1.0.0 |
| 診断: 構文エラー | ✅ | ⚠️ | ⚠️ 1.0.0 |
| 診断: ワークスペースクラスの未定義メソッド | ✅ | ⚠️ | ⚠️ 1.0.0 |
| 診断: モデルの未定義メソッド | ✅ | ―(Runtime Agentなし) | ― |
| 診断: 未定義のルートヘルパー | ✅ | ―(Runtime Agentなし) | ― |
| 診断: 引数の個数違い | ✅ | ⚠️ | ⚠️ 1.0.0 |
| 診断: gemを継承したクラスでの未定義メソッド・変数 | ✅ | ⚠️ | ⚠️ 1.0.0 |
| 診断: 一度も代入されない `@ivar` の読み取り | ✅ [^ivar] | ⚠️ | ― |
| シグネチャヘルプ: ワークスペース・標準ライブラリ・ルートヘルパー | ✅ | ⚠️(ルートヘルパーは―) | ⚠️ 1.0.0 |
| 参照検索・リネーム [^rename]・シンボル検索 | ✅ | ⚠️ | ⚠️ 1.0.0 |
| 診断: 引数の**型**違い | ⚠️ [^argtype] | ⚠️ | ⚠️ 1.0.0 |
| 診断: 開いているファイルだけでなくプロジェクト全体 | ✅ | ⚠️ | ⚠️ 1.0.0 |
| hover・補完でのドキュメント(RDoc/YARD)表示 [^doc] | ✅ | ⚠️ | ⚠️ 1.0.0 |
| セマンティックハイライト(ローカル変数とメソッド呼び出しの区別)。`.rb` とERBテンプレートのRuby領域の両方 | ✅ | ⚠️ | ⚠️ 1.0.0 |
| 補完: Active Record の `Relation` API(`where`・`order`・`limit`) | ✅ | ✅ | ― |
| インレイヒント(推論した型・引数名) | ✅ | ⚠️ | ⚠️ 1.0.0 |
| コードアクション/クイックフィックス | ✅ | ⚠️ | ⚠️ 1.0.0 |
| 型定義へ移動 | ✅ | ⚠️ | ⚠️ 1.0.0 |
| コールヒエラルキー(呼び出し元・呼び出し先) | ✅ | ⚠️ | ⚠️ 1.0.0 |
| ドキュメント内ハイライト(ファイル内の出現箇所) | ✅ | ⚠️ | ⚠️ 1.0.0 |
| `@` を打った時点でのインスタンス変数名の補完 | ✅ | ⚠️ | ⚠️ 1.0.0 |
| 検査ごとの診断severity設定 [^severity] | ✅ | ⚠️ | ⚠️ 1.0.0 |
| `require` の自動挿入 [^autorequire] | ― | ― | ✅ |
| シグネチャヘルプ: 活性引数のハイライト [^activeparam] | ✅ | ⚠️ | ⚠️ 1.0.0 |
| アプリケーション起動前のモデルのカラム・関連・スコープ | ✅ | ✅ | ― |
| インストール済み gem への補完・hover・定義へ移動・検査 | ✅ | ⚠️ | ⚠️ 1.0.0 |
| 部分テンプレートのローカル変数と、テンプレート内の呼び出しの綴り間違い | ✅ | ⚠️ | ― |
| 折りたたみ・構文に沿った選択・実装へ移動・型階層 | ✅ | ⚠️ | ⚠️ 1.0.0 |

[^severity]: 重大度の格下げ、格上げ、`none` による抑制ができます。`possible-nil`
    のように既定で無効な検査を有効にすることもできます。

[^autorequire]: 標準ライブラリの定数のうち、プロジェクトのどのファイルもまだ
    require していないものが対象です。大半を読み込み済みの Rails アプリケーション
    では提示しません。

[^activeparam]: キーワード引数は順序によらず名前で対応させます。過剰・未知・曖昧な引数に強調範囲を返さず、署名の文字列は表示します。

[^argtype]: オーバーロードのない RBS / RBI シグネチャが引数の型を書いていて、
    その型と渡した値の型の両方が単純なクラスである場合だけ報告します。

[^ivar]: `instance_variable_set` や、同じビューを描画する別のコントローラなど、
    解析が追えないものが代入しうる場合は報告しません。

[^rename]: マクロが宣言したメソッド(`attr_accessor :name`、
    `delegate :title, to: :author` など)はリネームせず拒否します。マクロの
    引数はマクロが読み取るソースであってメソッド名ではなく、書き換えると
    `attr_*` が返す ivar、`attr_accessor` が同時に宣言する2つ目のメソッド、
    `enum` がスコープ名と保存値の対応付けに使うラベル、`delegate` が委譲先で
    呼ぶメソッドまで変わってしまうためです(024.28)。

[^doc]: メソッド、クラス、定数の名前がある場所すべてが対象です。補完では、選んでいる
    項目についてシグネチャとあわせて表示します。

各項目の根拠と、Pylanceの機能の
うち意図的に**予定しない**ものは
[`docs/design/tasks/024-deferred-review-findings.md`](docs/design/tasks/024-deferred-review-findings.md)
(英語、024.R3)に記載しています。同じ計画をリリース単位で、「何ができるように
なるか」の形にまとめたものが [`docs/ROADMAP.ja.md`](docs/ROADMAP.ja.md) です。

このプロジェクトに変更を加える方は
[`docs/DOCUMENTATION_MAP.md`](docs/DOCUMENTATION_MAP.md) も参照して
ください。どの種類の変更がどの文書——`site/` 以下のページを含む——を古く
するか、そしてそのうちどの対応関係が既にテストで検査されているかを示して
います。

未定義メソッドを報告するのは、レシーバが応答しうるものをすべて読めた場合だけです。
自分のクラス、Ruby のコア、プロジェクトが使う gem のソースを読みます。モデル、
コントローラ、ジョブ、メーラーには Rails が起動時にメソッドを加えるため、実行中の
アプリケーションにも問い合わせます。どれかが欠けている場合は、何も言いません。

未定義の**変数**は独立した行にしていません。Rubyではローカル変数でない裸の識別子は
self上の呼び出しとしてパースされるため、変数のタイポは同じ検査が同じ制約のもとで
報告します。未代入の `@ivar` は事情が異なり(Rubyは例外ではなく `nil` を返す)、
独自の行を持ちます。

「―」は、その環境では成り立ちようがない機能です。多くはRuntime Agentしか
供給できないRails由来のデータに依存するためで、未信頼のワークスペースでは
Agentを意図的に起動せず、Railsアプリでなければ報告する対象がありません。
`@ivar` の2行だけは理由が異なります。Railsのコントローラ/ビュー規約で辿れる
ERBビューに限定した機能なので、素のRubyプロジェクトにはその前提がありません。
いずれにせよ、壊れているのではなく設計上存在しません。

素のRubyの列の⚠️は「動かない」という推測ではありません。現時点でもほとんどは
動作するはずです。1.0.0と併記しているのは、それを保証すること — Rails規約に
明示的な境界を設け、Railsでないプロジェクトで何を期待してよいかを規定すること
(`docs/design/tasks/024-deferred-review-findings.md` の024.R1) — が1.0.0に予約された
2条件の一方だからです。もう一方は残りのプラットフォームを検証して公開すること
です。それまでこの列は何も保証しません。

この表のバージョンの読み方は、patchが「新しく告知するものが無い」——利用者から
見た振る舞いはむしろ変わるのが普通です——minorが「ケイパビリティを告知した」、
majorが「利用者が依存していたものが動かなくなった」です。正式な定義は [`docs/PUBLISHING.md`](docs/PUBLISHING.md)
にあります。

各✅は [`docs/EXTENSION_CAPABILITIES.ja.md`](docs/EXTENSION_CAPABILITIES.ja.md)
の各行に対応します。同文書は「利用者が何をして、何が起きなければならないか」
を記述し、`core/spec/e2e/capabilities_spec.rb` が検証します。ただしこの
スイートがCIで走るのはLinux上で、対象はCoreのソースです。各行が記述して
いるのはdarwin-arm64と同梱Coreであり、そこで走らせているワークフローは
ありません。`vscode/scripts/verify-installed-extension.sh` はインストール済み
拡張機能をend-to-endで確認しますが、手動実行です。呼び出しているワークフローは
ありません。

## Status

`docs/design/tasks/001-*.md` 〜 `023.8-*.md` を実装済み(Apple Silicon向け
Marketplace Preview公開済み)。詳細は`docs/RELEASE_CHECKLIST.md`と
`docs/SUPPORT_MATRIX.ja.md`を参照。

- LSP transport、didOpen/didChange/didClose、Hover/completion/signature help
- Prismによる宣言抽出とdocumentSymbol、永続キャッシュによるwarm start
- ワークスペース索引・definition・workspace/symbol・find references・rename
- ローカル型推論(`ovallsp/explainType`)、RBS/RBI連携
- Runtime Agentプロセス管理(hello/status/snapshot/model/reload/shutdown)、
  exponential backoff付き自動再起動とcrash loop保護
- Rails routesからの`*_path`/`*_url`補完・signature help・definition
- Active Recordモデルのcolumn/association型推論、Rails DSL(enum/scope/delegate)
- controller→viewへのinstance variable伝播(ERB)
- opt-inのruntime型観測(Task 019)
- VSIXパッケージング、Ruby環境の自動解決(mise/asdf/rbenv/Homebrew/PATH)
- ログredaction、protocol version negotiation
- Extension/Core version・protocol handshake、LanguageClient lifecycle管理(Task 023)

`core/bin/ovallsp`はワークスペースroot直下に`bin/rails`があるRailsアプリを検出すると、
バックグラウンドスレッドでRuntime Agentを起動し、routesとmodelのsnapshotを取得して
補完・definition・型推論に反映する（Railsが無い/起動失敗時は静的機能のみで継続）。

VS Code拡張自体の利用者向け情報(インストール方法・設定・トラブル
シューティング等)は[`vscode/README.ja.md`](vscode/README.ja.md)を参照。

## Development

```bash
# Core Server
cd core
bundle install
bundle exec rspec

# VS Code Extension
cd vscode
npm install
npm run test:unit         # vscode API非依存の単体テスト
npm run test:integration  # Extension Development Hostでの実機テスト（VS Codeバイナリをダウンロードします）
```

## セキュリティと貢献について

- [SECURITY.ja.md](SECURITY.ja.md) — 脆弱性の報告方法と、ソース checkout に
  影響した過去の事故。
- 外部からの issue と Pull Request は Preview の間は受け付けていません。理由は
  冒頭の注記のとおりで、1.0.0 で再開します(`024.R10`)。リポジトリ自体の開発の
  進め方は [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)(英語)にあります。
