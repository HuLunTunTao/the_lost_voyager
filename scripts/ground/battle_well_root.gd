class_name BattleWellRoot
extends Node2D

## 单个重力井战场的物理根。位于独立 SubViewport 的 World2D 中，并加入 "ground" 组，
## 让现有名册、弹池、导弹和激光的 from_node 沿父链找到本井，而不是退回全局首个 Ground。

var combat_roster
var projectile_pool
var missile_batch
## 无人观察时指向 no-op 接收器，避免激光挂到全局 LaserVfxBatch 或创建粒子。
var laser_vfx_batch
## 多井宿主暂不提供 A* 栅格；显式保留空值，阻止原生退回全局 nav_grid。
var nav_grid = null
var battle_host
