# Pin npm packages by running ./bin/importmap

pin "application"
pin "@hotwired/turbo-rails", to: "turbo.min.js"
pin "@hotwired/stimulus", to: "stimulus.min.js"
pin "@hotwired/stimulus-loading", to: "stimulus-loading.js"
pin_all_from "app/javascript/controllers", under: "controllers"
# R-04 — Apache ECharts (§12.2), vendored as the official single-file UMD
# dist (echarts@5.6.0 from cdn.jsdelivr.net); the UMD assigns window.echarts
# on import, so the chart controller imports the pin and reads the global.
# jspm's per-file ESM graph (hundreds of zrender modules) cannot be pinned
# offline, so the dist bundle is vendored instead of a `bin/importmap pin`.
pin "echarts", to: "echarts.min.js"
