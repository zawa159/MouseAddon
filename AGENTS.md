# MouseAddon の開発ルール

作業前に [AddonPrograms の共通ルール](../AGENTS.md) を確認する。

Git 運用は [共通ルールの Git と作業報告](../AGENTS.md#git-と作業報告) に従う。dev で自動テストと `TASKS.md` の更新を行い、コミットと origin/dev への push は個別承認なしで実施できる。正式版として利用する main/master への反映には、ユーザーによる実機確認と明示承認が必要。

- 実行には AutoHotkey v2.0 が必要。
- 自動テスト環境と開発タスクの状況は [TASKS.md](TASKS.md) に記録する。
