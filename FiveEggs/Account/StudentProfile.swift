import Foundation
import WUSTFoundation

nonisolated struct StudentProfile: Codable, Sendable {
    let name: String
    let studentID: String
    let college: String
    let major: String
    let className: String
    let birthday: String
    let sex: String
    let nationality: String
    let hometown: String
    let idNumber: String

    init(_ student: StudentInfo) {
        name = student.name
        studentID = student.studentID
        college = student.college
        major = student.major
        className = student.className
        birthday = student.birthday
        sex = student.sex
        nationality = student.nationality
        hometown = student.hometown
        idNumber = student.idNumber
    }

    init(studentID: String) {
        self.init(StudentInfo(
            name: "", studentID: studentID, college: "", major: "", className: "",
            birthday: "", sex: "", nationality: "", hometown: "", idNumber: ""
        ))
    }

    static let demo = StudentProfile(StudentInfo(
        name: String(localized: "演示同学"),
        studentID: "2026000000",
        college: String(localized: "计算机科学与技术学院"),
        major: String(localized: "计算机科学与技术"),
        className: String(localized: "计算机 2601 班"),
        birthday: "",
        sex: "",
        nationality: "",
        hometown: "",
        idNumber: ""
    ))
    #if DEBUG
    static let preview = demo
    #endif
}
