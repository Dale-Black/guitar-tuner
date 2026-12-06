# Layout.jl - Full-viewport studio instrument shell for Guitar Tuner

function _tuner_asset(path::AbstractString)
    bp = rstrip(get(ENV, "SNAPSHOT_BASE_PATH", ""), '/')
    p = startswith(path, "/") ? path : "/" * path
    return isempty(bp) ? p : bp * p
end

function Layout(children...)
    Div(
        :id => "tuner-app-root",
        :class => "tuner-viewport",
        children...,
    )
end
