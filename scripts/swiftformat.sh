#! /bin/sh

# Xcode Cloud sets CI=TRUE, GitHub Actions CI=true
if [ "$CI" = "true" ] || [ "$CI" = "TRUE" ]; then
	echo "CI detected - skipping SwiftFormat."
	exit 0
fi

function assertEnvironment {
	if [ -z $1 ]; then 
		echo $2
		exit 127
	fi
}

assertEnvironment "${SRCROOT}" "Please set SRCROOT to project root folder"

unset SDKROOT

swift run -c release --package-path BuildTools swiftformat "${SRCROOT}" \
--enable andOperator,\
anyObjectProtocol,\
blankLinesAroundMark,\
blankLinesAtEndOfScope,\
blankLinesAtStartOfScope,\
blankLinesBetweenScopes,\
consecutiveBlankLines,\
consecutiveSpaces,\
duplicateImports,\
elseOnSameLine,\
emptyBraces,\
enumNamespaces,\
fileHeader,\
hoistPatternLet,\
indent,\
isEmpty,\
leadingDelimiters,\
linebreakAtEndOfFile,\
linebreaks,\
modifierOrder,\
numberFormatting,\
preferKeyPath,\
redundantBackticks,\
redundantBreak,\
redundantExtensionACL,\
redundantFileprivate,\
redundantGet,\
redundantLet,\
redundantLetError,\
redundantNilInit,\
redundantObjc,\
redundantParens,\
redundantPattern,\
redundantRawValues,\
redundantReturn,\
redundantSelf,\
redundantType,\
redundantVoidReturnType,\
semicolons,\
sortedImports,\
sortedSwitchCases,\
spaceAroundBraces,\
spaceAroundBrackets,\
spaceAroundComments,\
spaceAroundGenerics,\
spaceAroundOperators,\
spaceAroundParens,\
spaceInsideBraces,\
spaceInsideBrackets,\
spaceInsideComments,\
spaceInsideGenerics,\
spaceInsideParens,\
strongOutlets,\
strongifiedSelf,\
todos,\
trailingCommas,\
trailingSpace,\
typeSugar,\
unusedArguments,\
void,\
wrap,\
wrapArguments,\
wrapAttributes,\
wrapEnumCases,\
wrapMultilineStatementBraces,\
wrapSwitchCases \
--disable braces,\
redundantInit,\
trailingClosures \
--commas inline \
--exponentcase uppercase \
--header strip \
--hexliteralcase uppercase \
--ifdef indent \
--indent 4 \
--self remove \
--semicolons never \
--swiftversion 5.2 \
--trimwhitespace always \
--maxwidth 130 \
--wraparguments before-first \
--funcattributes same-line \
--typeattributes same-line \
--varattributes same-line \
--wrapcollections before-first \
--exclude Pods \
--exclude Generated \
--exclude R.generated.swift \
--exclude fastlane/swift \
--exclude Dependencies \
--exclude LoopKit \
--exclude LibreTransmitter \
--exclude G7SensorKit \
--exclude dexcom-share-client-swift \
--exclude RileyLinkKit \
--exclude MinimedKit \
--exclude TidepoolService \
--exclude DanaKit \
--exclude MedtrumKit \
--exclude OmnipodKit \
--exclude LibreLoop \
--exclude RoundWhiteDiscKit \
--exclude AccuChekKit \
--exclude EversenseKit \
--exclude SyaiKit \
--exclude G6SensorKit \
--exclude TandemKit \
--exclude LupedSmartwatchKit
      
