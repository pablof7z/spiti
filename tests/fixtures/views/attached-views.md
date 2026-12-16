---
color: blue
views:
- /views/base
- id: next
  name: Next
  extends: /views/base
  archived: include
  viewAs: calendar
  sort: due
  where:
    all:
    - - due
      - '>='
      - [0, days, in the future]
    - any: [[tags, in, [urgent]], [mentions, in, [current_user]]]
  extra:
    useMemberColor: true
project: North
---
# Host