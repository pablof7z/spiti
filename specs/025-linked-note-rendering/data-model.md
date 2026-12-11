# Data model

A workspace entry can carry two optional strings read from its leading YAML mapping. Absent, invalid, non-string and whitespace-only values contribute no text. A linked list row projects the target's metadata using the same workspace path as navigation. A checklist can fall back to the existing two-line body excerpt. The tag color slot is derived from the normalized tag at render time. Neither projection changes stored Markdown.
