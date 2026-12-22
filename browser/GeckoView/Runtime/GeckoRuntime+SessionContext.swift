//
//  GeckoRuntime+SessionContext.swift
//  GeckoView
//

public extension GeckoRuntime {
    /// Removes the cookies and site data of one session context.
    static func clearData(forSessionContext contextID: String) {
        GeckoEventDispatcherWrapper.runtimeInstance.dispatch(
            type: "GeckoView:ClearSessionContextData",
            message: ["contextId": contextID]
        )
    }
}
