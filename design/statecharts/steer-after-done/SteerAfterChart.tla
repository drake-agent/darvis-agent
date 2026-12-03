--------------------------- MODULE SteerAfterChart ---------------------------
(* Chart of the 끝나고 하기 flow: the verified model SteerAfterDone
   (.cursor/skills/verify-steer-after-done/SteerAfterDone.tla) with a bound that
   keeps the chart under 500 states: the second delivery run starts only while
   the first one is past reading the record (where the double hand-over race
   lives). *)
EXTENDS SteerAfterDone

ChartLimit == pc[2] /= "idle" => pc[1] \notin {"idle", "ready", "getting"}
=============================================================================
