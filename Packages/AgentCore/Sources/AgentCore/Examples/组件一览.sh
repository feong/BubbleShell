#!/bin/bash
# 卡片能用的全部组件，照着抄就行
# 这里的数字是写死的，换成你自己的数据即可。"refresh" 是多少秒后再运行一次。
cat <<'JSON'
{
  "title": "组件一览", "icon": "square.grid.2x2", "value": "示例", "width": 2, "refresh": 0,
  "items": [
    {"type": "row", "items": [
      {"type": "stat", "label": "大数字", "value": "128", "note": "比昨天多 12", "color": "green"},
      {"type": "gauge", "value": 72, "max": 100, "label": "仪表盘", "text": "72%"},
      {"type": "chart", "style": "pie", "values": [5, 3, 2], "labels": ["甲", "乙", "丙"]}
    ]},
    {"type": "progress", "value": 6, "max": 10, "label": "进度条", "text": "6 / 10"},
    {"type": "grid", "columns": 2, "items": [
      {"type": "chart", "style": "line", "label": "折线图", "values": [3, 5, 4, 8, 6, 9, 7], "labels": ["一", "二", "三", "四", "五", "六", "日"]},
      {"type": "chart", "style": "bar", "label": "柱状图", "values": [12, 18, 9, 22], "labels": ["春", "夏", "秋", "冬"], "color": "orange"}
    ]},
    {"type": "divider"},
    {"type": "table", "headers": ["表格", "数量"], "rows": [["苹果", 3], ["梨", 5]]},
    {"type": "status", "icon": "checkmark.circle.fill", "label": "图标和状态", "value": "正常", "color": "green"},
    {"type": "text", "text": "文字，可以改大小、粗细和颜色。", "size": "small", "color": "secondary"}
  ]
}
JSON
