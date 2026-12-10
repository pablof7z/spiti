# Spiti group CLI

A Mac operator can create a Spiti+ group and privately pass a named invitation to someone using the iPhone app.

- An explicit group name and creator display name create an empty group with one founding member. Retrying the same command returns the same group ID.
- An explicit group and recipient name produce a standard Spiti+ invitation URL. Retrying the same invitation returns its original URL while that membership remains authorized.
- The operator can serve the group from the Mac so the recipient can redeem the URL. The recipient joins using the existing iPhone flow.
- Blank or invalid names, a missing group, or a busy store fail with actionable errors before changing membership.
- CLI groups and endpoint keys use private local storage. The operator chooses where to share the bearer URL. Only authorized peers can access the workspace.
