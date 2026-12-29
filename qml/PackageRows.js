.pragma library
.import "Types.js" as Pmu
.import "Stages.js" as Stages

// What can be done with a package's row (`pm_ui.package_row` of the contract),
// as the backend says it: the table, the cards and the details ask here.
//
// `installStage`, `errorMessage` and the `download…` fields are in the contract,
// and nobody fills them yet: the Package Manager tells its progress only to who
// asked for the install, which is Basecamp. Until that reaches the backend every
// row has stage None, and what the views say of the other stages is never seen.

// A request about it is with Basecamp: the person has not answered, or Basecamp
// does what they approved. Which of the two, nobody tells the backend.
function waiting(r) {
    return !!r && r.requestState === 1
}

// It can go: the backend says so, and nothing is under way with it.
function canUninstall(r) {
    return !!r && r.canUninstall === true && !waiting(r) && !Stages.removing(r.installStage)
}
