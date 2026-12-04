# Chuyển từ codex-become-worker 0.3.0

Bản cài hiện có vẫn dùng được `.codex-worker/bin/cx` và cấu hình cũ. Gói nguồn giữ `bin/cx` và hỗ trợ `bash install.sh --legacy TARGET` với các tùy chọn cài của 0.3.0. Toàn bộ cấu hình, nhánh và kết quả của các tác vụ cũ nằm ở vị trí ban đầu.

Cài skill 1.0.0 bên cạnh bản cũ. Rà `boss.config.json` và chuyển các thiết lập dự án trước khi giao tác vụ mới.

| Thiết lập 0.3.0 | Thiết lập 1.0.0 |
| --- | --- |
| `CX_BASE_BRANCH` | `integrationBranch` |
| `CX_SETUP_CMD`, `CX_SHARE_DIRS` | Các bước `prepare` với lệnh, file mốc và đầu vào tùy chọn. Cài dependency riêng cho worktree hoặc sao chép cache của dự án vào worktree. |
| `CX_QA_TYPECHECK`, `CX_QA_LINT`, `CX_QA_TEST`, `CX_QA_EXTRA` | Các bước `qa` theo thứ tự. Dùng script dự án tự chọn đúng file cần kiểm. |
| `CX_FORBIDDEN` | `forbidden` và danh sách phạm vi trong plan. |
| `CX_MODEL`, `CX_PLAN_MODEL`, `CX_REVIEW_MODEL` | `--engine` và `--model` cho từng lượt. |
| `CX_TIMEOUT` | `limits.timeoutSeconds` |
| `CX_SHIP_CMD` | `deploy`, chạy khi gọi `boss ship TASK --deploy`. |

Thêm `planner`, `plan_review` và danh sách `allowed` theo từng dòng vào front matter của plan. Tác vụ đang chạy có thể hoàn tất bằng `cx`. Nếu chuyển giữa chừng, tạo tác vụ Boss mới, chuyển patch sang, rà diff rồi tạo bằng chứng QA và phê duyệt mới.

| Lệnh 0.3.0 | Lệnh 1.0.0 |
| --- | --- |
| `cx ask FILE NAME` | `boss ask NAME FILE` |
| `cx plan FILE NAME` | `boss plan NAME FILE` |
| `cx fix FILE NAME` với brief | Chạy `boss plan NAME FILE`, kiểm plan nháp, rồi gọi `boss fix NAME DRAFT`. |
| `cx run PLAN NAME` | `boss fix NAME PLAN` |
| `cx verify FILE NAME` | `boss verify NAME FILE` |
| `cx qa NAME`, `cx sync NAME`, `cx status` | `boss qa NAME`, `boss sync NAME`, `boss status NAME` |
| `cx ship NAME` | Chạy `boss qa NAME`, `boss diff NAME`, `boss approve NAME --reason TEXT`, rồi gọi `boss ship NAME`. Publish theo quyền đã được giao. |
| `cx queue` | Dùng tên riêng cho từng tác vụ. Giới hạn slot trong cấu hình áp dụng cho các lượt đồng thời. Điều phối review và phê duyệt từng tác vụ trước khi tích hợp. |
| `cx clean NAME` | `boss clean NAME` sau khi ship. |

Hết quota vẫn trả mã 75 và lưu WIP trong phạm vi plan để bàn giao. Ở bản 1.0.0, mỗi tác vụ chạy một lượt worker tại một thời điểm. Dùng bản plan đã lưu để chạy lại tác vụ và chọn model mạnh hơn khi giao review. Các profile, sổ token, tự động nối lại session và đọc quota Codex trước khi chạy vẫn có trong `cx`.
