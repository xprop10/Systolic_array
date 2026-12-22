# POST_GLOBAL_PLACE_TCL: drop the boxes, so buffers and clock cells can go beside their logic

proc release_region {name} {
  set block [ord::get_db_block]
  set group [$block findGroup $name]
  if {$group eq "NULL"} return
  odb::dbGroup_destroy $group
  odb::dbRegion_destroy [$block findRegion $name]
  puts "place_region $name: released"
}

release_region requant
release_region scheduler
