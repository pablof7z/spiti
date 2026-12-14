# Native UI Anti-Mimic Audit (Spec Kit Extension)

Mandatory Spec Kit hooks (`after_plan`, `after_implement`, `after_converge`) that prevent agents from hand-rolling fake native UI components and grading their own work.

Instead of regex blacklists (which are endless whack-a-mole), each hook dispatches a fresh, zero-context reviewer subagent against only the raw plan or raw Swift diff and requires positive runtime UIKit hierarchy assertions for new native surfaces.
