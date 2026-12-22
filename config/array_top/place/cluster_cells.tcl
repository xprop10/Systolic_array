# PRE_GLOBAL_PLACE_TCL for another floorplan: small connected clusters from partition.tcl's result,
# which gpl keeps together. sizes and limits in partition.mk

proc cluster_checks {solution} {
  if {$::env(PAR_PLACE_CLUSTER_SIZE) < 2 || $::env(PAR_PLACE_MAX_CLUSTERS) < 0 || $::env(PAR_PLACE_MAX_FANOUT) < 2} {
    error "Invalid cluster size, cluster limit or fanout limit"
  }
  if {![file exists $solution]} {
    error "partition_place: missing $solution; run the post-floorplan partition hook"
  }
}

# macros, buffers and clock gates stay out of clusters
proc can_cluster {master} {
  set name [$master getName]
  return [expr {[$master getType] ne "BLOCK" && ![string match -nocase "*BUF*" $name] &&
    ![string match -nocase "*ICG*" $name]}]
}

# instance -> partition, in the solution file's order
proc read_partition {solution} {
  set block [ord::get_db_block]
  set part_of [dict create]
  set fh [open $solution r]
  while {[gets $fh line] >= 0} {
    if {[llength $line] < 2} continue
    lassign $line name part
    set inst [$block findInst $name]
    if {$inst in {NULL ""} || ![can_cluster [$inst getMaster]]} continue
    # a cluster never crosses a placement fence (place_regions.tcl)
    set group [$inst getGroup]
    if {$group ni {NULL ""}} { set part "$part/[$group getName]" }
    dict set part_of $name $part
  }
  close $fh
  return $part_of
}

# a net's cells in the partition, by part
proc net_parts {net part_of} {
  set by_part [dict create]
  foreach pin [$net getITerms] {
    set name [[$pin getInst] getName]
    if {[dict exists $part_of $name]} { dict lappend by_part [dict get $part_of $name] $name }
  }
  return $by_part
}

# cell -> cells it shares a small net with, inside its own part. each net is a chain, not a clique
proc connect_cells {part_of} {
  set block [ord::get_db_block]
  set near [dict create]
  set seen [dict create]
  foreach name [dict keys $part_of] {
    foreach pin [[$block findInst $name] getITerms] {
      set net [$pin getNet]
      if {$net eq "NULL" || [dict exists $seen [$net getName]]} continue
      dict set seen [$net getName] 1
      if {[llength [$net getITerms]] > $::env(PAR_PLACE_MAX_FANOUT)} continue
      foreach members [dict values [net_parts $net $part_of]] {
        set members [lsort -unique $members]
        foreach a [lrange $members 0 end-1] b [lrange $members 1 end] {
          dict lappend near $a $b
          dict lappend near $b $a
        }
      }
    }
  }
  return $near
}

# breadth first from start, up to size cells. marks them in the caller's taken
proc grow_cluster {start near size taken_var} {
  upvar $taken_var taken
  set queue [list $start]
  set cluster {}
  while {[llength $queue] && [llength $cluster] < $size} {
    set queue [lassign $queue cell]
    if {[dict exists $taken $cell]} continue
    dict set taken $cell 1
    lappend cluster $cell
    if {![dict exists $near $cell]} continue
    foreach next [dict get $near $cell] {
      if {![dict exists $taken $next] && $next ni $queue} { lappend queue $next }
    }
  }
  return $cluster
}

proc cells_area {names} {
  set block [ord::get_db_block]
  set area 0
  foreach name $names {
    set master [[$block findInst $name] getMaster]
    incr area [expr {[$master getWidth] * [$master getHeight]}]
  }
  return $area
}

# part -> its cells, in the solution file's order
proc cells_by_part {part_of} {
  set cells [dict create]
  dict for {name part} $part_of { dict lappend cells $part $name }
  return $cells
}

proc cluster_cells {} {
  set out_dir [file join $::env(REPORTS_DIR) partition_place]
  set solution [file join $out_dir partition.part]
  set size $::env(PAR_PLACE_CLUSTER_SIZE)
  set limit $::env(PAR_PLACE_MAX_CLUSTERS)
  cluster_checks $solution
  puts "partition_place: reading [file tail $solution], connected cluster_size=$size"

  set part_of [read_partition $solution]
  set near [connect_cells $part_of]
  set report [open [file join $out_dir clusters.tsv] w]
  puts $report "partition\tcluster\tinstances\tarea_dbu2"
  set cells [cells_by_part $part_of]
  set parts [lsort -dictionary [dict keys $cells]]
  if {![llength $parts]} { error "partition_place: no eligible cells matched $solution" }
  set per_part [expr {max(1, int(ceil(double($limit) / [llength $parts])))}]

  set taken [dict create]
  set total 0
  foreach part $parts {
    set id 0
    foreach start [dict get $cells $part] {
      if {$total >= $limit || $id >= $per_part} break
      if {[dict exists $taken $start]} continue
      set cluster [grow_cluster $start $near $size taken]
      if {[llength $cluster] < 2} continue
      placement_cluster {*}$cluster
      puts $report "$part\t$id\t[llength $cluster]\t[cells_area $cluster]"
      incr id
      incr total
    }
    puts "partition_place: part=$part cells=[llength [dict get $cells $part]]\
      area_dbu2=[cells_area [dict get $cells $part]] GPL_clusters=$id"
  }
  close $report
  puts "partition_place: created $total connected clusters (limit $limit); outputs in $out_dir"
}

cluster_cells
