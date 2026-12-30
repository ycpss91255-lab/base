# Bridge call sites

`toml_bridge_parse` / `toml_bridge_merge` 的每個呼叫點，與取代它的 Go
`config-gen` 指令及 slice issue 的對照（base#1939，屬於 base#1395 /
[ADR-00000039](../adr/00000039-config-generator-in-go.md)）。

`test/bats/unit/bridge_call_sites_spec.bats` 掃描 `dist/script/docker/lib/`
下的呼叫，略過註解行與 `toml_bridge.sh`。第一欄使用 `檔案:函式名稱`，
路徑相對於 `dist/script/docker/lib/`。同一函式內依出現順序編號，第一個呼叫
不加尾碼，第二個起加上 `#2`、`#3` 等。函式外的呼叫記為 `檔案:<top>`。

漏列呼叫點、列出已不存在的呼叫點或重複列出同一鍵值都會讓測試失敗。
各 slice 完成時請同步更新本表。

`config-gen` 指令尚未存在時寫 `none yet`，狀態寫 `open`。

| 檔案:函式名稱 | 呼叫 | config-gen 指令 | slice | 狀態 |
|---|---|---|---|---|
| `conf.sh:_toml_tokenize` | `toml_bridge_parse --kv` | none yet | S10a #1870 | open |
| `conf.sh:_conf_load_layers` | `toml_bridge_merge --kv` | none yet | S10a #1870 | open |
| `conf.sh:_conf_toml_removal_applied` | `toml_bridge_parse --kv` | none yet | S13c #1883 | open |
| `conf.sh:_conf_toml_removal_applied#2` | `toml_bridge_parse --kv` | none yet | S13c #1883 | open |
| `conf.sh:_conf_commit_toml` | `toml_bridge_parse --kv` | none yet | S13c #1883 | open |
| `conf.sh:_conf_toml_unasked_loss` | `toml_bridge_parse --kv` | none yet | S13c #1883 | open |
| `conf.sh:_conf_toml_unasked_loss#2` | `toml_bridge_parse --kv` | none yet | S13c #1883 | open |
| `setup_conf.sh:_setup_conf_local_sections` | `toml_bridge_parse --empty-arrays` | none yet | S10c #1872 | open |
| `setup_cmd.sh:_setup_conf_check_known` | `toml_bridge_parse --empty-families` | none yet | S10b #1871 | open |
| `config_summary.sh:_print_config_summary` | `toml_bridge_parse --entries` | none yet | S13a #1881 | open |
| `dockerfile_migrate.sh:_dfm_conf_declares_redirect` | `toml_bridge_parse --kv` | none yet | S13b #1882 | open |
| `ini_to_toml_migrate.sh:_ini_to_toml_commit` | `toml_bridge_parse --kv` | none yet | S16 #1452 | open |
