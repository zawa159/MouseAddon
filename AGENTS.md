# MouseAddon の開発ルール

作業前に [AddonPrograms の共通ルール](../AGENTS.md) を確認する。

Git 運用は [共通ルールの Git と作業報告](../AGENTS.md#git-と作業報告) に従う。開発・修正と自動テストの後に `TASKS.md` を更新し、個別承認なしで `dev` へのコミットと `origin/dev` への push まで行う。実機確認は公開後に依頼する。今後の個別指示に明示された push 禁止は優先する。正式版の `main` / `master` への反映はユーザーの実機確認と明示承認の後に行う。

- 実行には AutoHotkey v2.0 が必要。
- 自動テスト環境と開発タスクの状況は [TASKS.md](TASKS.md) に記録する。
