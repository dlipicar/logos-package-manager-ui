.pragma library

// Made by contract.py from contracts/package_manager_ui_backend.cddl. Do not edit.
var packageRow = {
    "name": "",
    "moduleName": "",
    "displayName": "",
    "description": "",
    "packageType": "",
    "category": "",
    "version": "",
    "installedVersion": "",
    "manifestDigest": "",
    "repositoryUrl": "",
    "repositoryLabel": "",
    "sourceKey": "",
    "installStatus": 0,
    "installStage": 0,
    "rowAction": 0,
    "notAvailableReason": 0,
    "downloadSource": 0,
    "installed": false,
    "canUninstall": false,
    "updateAvailable": false,
    "checked": false,
    "selectedVersionIndex": 0,
    "versionTotal": 0,
    "sizeBytes": "0",
    "releaseDate": "",
    "downloadReceived": "0",
    "downloadTotal": "0",
    "downloadTransport": "",
    "downloadFellBack": false,
    "signerKid": "",
    "signerFingerprint": "",
    "trustStatus": "",
    "claimedSignerName": "",
    "iconUrl": "",
    "errorMessage": "",
    "requestState": 0,
    "requestMessage": ""
}
var viewState = {
    "loading": false,
    "loaded": false,
    "loadError": "",
    "waitingRequests": 0,
    "requestsAvailable": false,
    "catalogState": 0,
    "catalogError": "",
    "online": false,
    "downloadSource": "",
    "storageState": "",
    "hostVariant": "",
    "categories": [],
    "selectedCategoryIndex": 0,
    "availableTypes": [],
    "selectedTypeIndex": 0,
    "searchText": "",
    "installStateFilter": 0,
    "showUnavailable": false,
    "pageSize": 0,
    "currentPage": 0,
    "totalPackages": 0,
    "availableHere": 0,
    "repositoriesTotal": 0,
    "sortRole": "",
    "sortOrder": 0,
    "runnableActions": 0
}
var details = {
    "row": {},
    "dependencies": [],
    "availableVersions": [],
    "permissions": [],
    "requirements": []
}
var methods = {
    "answerReveal": [
        "dispatch",
        "error",
        "ok"
    ],
    "cancelRequest": [
        "handle"
    ],
    "getPackageDetails": [
        "name",
        "repositoryUrl"
    ],
    "getViewState": [],
    "manageRepositories": [],
    "packagesSnapshot": [
        "limit",
        "offset"
    ],
    "refresh": [],
    "requestInstall": [
        "package",
        "repositoryUrl",
        "version"
    ],
    "requestInstallFromSource": [
        "object",
        "package",
        "storage",
        "version"
    ],
    "requestUninstall": [
        "package"
    ],
    "requestUpgrade": [
        "package",
        "repositoryUrl",
        "targetVersion"
    ],
    "resolvePackage": [
        "package",
        "version"
    ],
    "setCategory": [
        "categoryIndex"
    ],
    "setFilter": [
        "categoryIndex",
        "currentPage",
        "installStateFilter",
        "pageSize",
        "searchText",
        "showUnavailable",
        "sortOrder",
        "sortRole",
        "typeIndex"
    ],
    "setRowVersion": [
        "name",
        "repositoryUrl",
        "versionIndex"
    ],
    "togglePackage": [
        "checked",
        "name",
        "repositoryUrl"
    ],
    "verifyPackage": [
        "object",
        "package",
        "sourceKind",
        "storage",
        "version"
    ]
}
var events = {
    "changeEnded": [
        "change"
    ],
    "errorOccurred": [
        "errorType",
        "message"
    ],
    "loadFailed": [
        "error"
    ],
    "packageDetailsLoaded": [
        "category",
        "displayName",
        "name",
        "packageType",
        "signerFingerprint",
        "trustStatus",
        "version"
    ],
    "packagesDelta": [
        "newRevision",
        "ops",
        "prevRevision"
    ],
    "requestSettled": [
        "approved",
        "error",
        "handle",
        "kind",
        "package",
        "resolution",
        "version"
    ],
    "revealRequested": [
        "dispatch",
        "intent",
        "name"
    ],
    "viewStateChanged": [
        "availableHere",
        "availableTypes",
        "catalogError",
        "catalogState",
        "categories",
        "currentPage",
        "downloadSource",
        "hostVariant",
        "installStateFilter",
        "loadError",
        "loaded",
        "loading",
        "online",
        "pageSize",
        "repositoriesTotal",
        "requestsAvailable",
        "runnableActions",
        "searchText",
        "selectedCategoryIndex",
        "selectedTypeIndex",
        "showUnavailable",
        "sortOrder",
        "sortRole",
        "storageState",
        "totalPackages",
        "waitingRequests"
    ]
}
