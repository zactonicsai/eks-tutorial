# GitOps repo layout

Copy this folder into its OWN git repository. Argo CD watches it.

```
gitops/
├── apps/                     <- the "app-of-apps" folder. One file = one Application.
│   ├── 01-monitoring.yaml
│   └── 02-demo-app.yaml
└── bootstrap/
    ├── project.yaml          <- AppProject: guard rails for what apps may do
    └── root-app.yaml         <- the single Application you apply by hand, once
```

## The golden rule of GitOps
**Nobody runs `kubectl apply` in production. Ever.**
You change a file, open a pull request, someone reviews it, it merges, and Argo
makes the cluster match. The cluster is a *copy* of git, not the source of truth.

If someone edits the cluster by hand, `selfHeal: true` puts it back within
3 minutes. That is the feature, not a bug.
