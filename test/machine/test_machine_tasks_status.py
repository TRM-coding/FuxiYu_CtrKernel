import asyncio
import sys
from datetime import datetime
from pathlib import Path

import pytest

from ...config import CommsConfig
from ...constant import ContainerStatus, MachineStatus, MachineTypes, OperationType
from ...models.containers import Container
from ...models.machine import Machine
from ...models.operation_log import OperationLog
from ...repositories import containers_repo, machine_repo
from ...extensions import session_scope
from ...services import machine_tasks
from ...services.container_module import node_comms
from ...services.container_module.node_comms_modules import websocket
from ..factories import bind_user_container, create_container, create_machine, create_user

# 枚举对齐测试（契约 C8）需要跨仓库导入 NodeKernel（同 test_machine_enrollment_wss 模式）
NODE_ROOT = Path(__file__).resolve().parents[3] / "FuxiYu_NodeKernel"
if str(NODE_ROOT.parent) not in sys.path:
    sys.path.insert(0, str(NODE_ROOT.parent))


class _ClosingWebSocket:
    def __init__(self, uid: str):
        self.scope = {"query_string": f"uid={uid}".encode("utf-8")}
        self.accepted = False
        self.close_calls = []

    async def accept(self):
        self.accepted = True

    # 契约命名跟随 websockets >= 14 的 asyncio 客户端：收帧入口是 recv()
    async def recv(self):
        raise RuntimeError("wss closed")

    async def close(self, code=None):
        self.close_calls.append(code)


class _FramesThenRaiseWebSocket(_ClosingWebSocket):
    """先吐帧（可能坏帧），耗尽后抛异常断开。"""

    def __init__(self, uid: str, frames: list[str]):
        super().__init__(uid)
        self.frames = list(frames)

    async def recv(self):
        if self.frames:
            return self.frames.pop(0)
        raise RuntimeError("wss closed")


def test_update_machine_missing_machine_returns_false(db_session):
    assert machine_tasks.Update_machine(999999, machine_name="missing") is False


def test_update_machine_regular_update_calls_repo(db_session):
    machine = create_machine(machine_name="update_machine")

    assert machine_tasks.Update_machine(machine.id, machine_name="updated_machine") is True

    db_session.expire_all()
    assert db_session.get(Machine, machine.id).machine_name == "updated_machine"


@pytest.mark.parametrize("value", ["bad", -1])
def test_update_machine_rejects_non_integer_or_negative_shared_size(db_session, value):
    """移除 8GB 硬码不等于放开输入：非整数与负数仍拒绝（error_reason 不变）。"""
    machine = create_machine(max_memory_gb=32)

    with pytest.raises(ValueError) as excinfo:
        machine_tasks.Update_machine(machine.id, max_shared_gb=value)

    assert getattr(excinfo.value, "error_reason") == "update_failed"


def test_update_machine_accepts_shared_above_8_within_memory(db_session):
    """shared 是机器可配置限额：32GB 内存下共享 16GB 可保存。

    旧实现固定以「> 8GB」拒绝，把这类合法配置一并挡掉（2026-10 决策移除）。
    """
    machine = create_machine(max_memory_gb=32, max_shared_gb=8)

    assert machine_tasks.Update_machine(machine.id, max_shared_gb=16) is True

    db_session.expire_all()
    assert db_session.get(Machine, machine.id).max_shared_gb == 16


def test_update_machine_rejects_max_shared_greater_than_target_memory(db_session):
    """超过 8GB 且超过**本次请求**的内存上限 → 仍拒绝。"""
    machine = create_machine(max_memory_gb=8)

    with pytest.raises(ValueError, match="cannot be greater") as excinfo:
        machine_tasks.Update_machine(machine.id, max_shared_gb=16, max_memory_gb=8)

    assert getattr(excinfo.value, "error_reason") == "update_failed"


def test_update_machine_rejects_shared_above_current_memory(db_session):
    """超过 8GB 且超过**当前记录**的内存上限 → 仍拒绝，且不落库。"""
    machine = create_machine(max_memory_gb=8, max_shared_gb=4)

    with pytest.raises(ValueError, match="cannot be greater") as excinfo:
        machine_tasks.Update_machine(machine.id, max_shared_gb=16)

    assert getattr(excinfo.value, "error_reason") == "update_failed"
    db_session.expire_all()
    assert db_session.get(Machine, machine.id).max_shared_gb == 4


def test_update_machine_rejects_fractional_shared_size(db_session):
    """非整小数（3.5）必须显式拒绝，MUST NOT 被 int() 静默截断成 3。"""
    machine = create_machine(max_memory_gb=32, max_shared_gb=4)

    with pytest.raises(ValueError, match="no fractional part") as excinfo:
        machine_tasks.Update_machine(machine.id, max_shared_gb=3.5)

    assert getattr(excinfo.value, "error_reason") == "update_failed"
    assert "3.5" in str(excinfo.value)
    db_session.expire_all()
    assert db_session.get(Machine, machine.id).max_shared_gb == 4


def test_update_machine_accepts_integral_string_and_float_shared_size(db_session):
    """能解析的整数字符串与整数值浮点仍兼容（不扩张其它字段策略）。"""
    machine = create_machine(max_memory_gb=32, max_shared_gb=4)

    assert machine_tasks.Update_machine(machine.id, max_shared_gb="16") is True
    db_session.expire_all()
    assert db_session.get(Machine, machine.id).max_shared_gb == 16

    assert machine_tasks.Update_machine(machine.id, max_shared_gb=12.0) is True
    db_session.expire_all()
    assert db_session.get(Machine, machine.id).max_shared_gb == 12


def test_update_machine_rejects_memory_lowered_below_existing_shared(db_session):
    """只改内存上限也必须满足 shared<=mem：既不动用户的值，也不落同请求的其它字段。"""
    machine = create_machine(max_memory_gb=32, max_shared_gb=16, machine_name="before_reject")

    with pytest.raises(ValueError, match="cannot be greater") as excinfo:
        machine_tasks.Update_machine(machine.id, max_memory_gb=8, machine_name="renamed")

    assert getattr(excinfo.value, "error_reason") == "update_failed"
    db_session.expire_all()
    refreshed = db_session.get(Machine, machine.id)
    assert refreshed.max_shared_gb == 16
    assert refreshed.max_memory_gb == 32
    assert refreshed.machine_name == "before_reject"


def test_update_machine_accepts_memory_lowered_to_existing_shared(db_session):
    """内存下调到仍 >= 既有共享上限 → 放行。"""
    machine = create_machine(max_memory_gb=32, max_shared_gb=16)

    assert machine_tasks.Update_machine(machine.id, max_memory_gb=16) is True

    db_session.expire_all()
    refreshed = db_session.get(Machine, machine.id)
    assert refreshed.max_memory_gb == 16
    assert refreshed.max_shared_gb == 16


def test_update_machine_accepts_equal_shared_and_memory_in_one_request(db_session):
    """同请求把共享与内存都设为 8 → 相等即合法。"""
    machine = create_machine(max_memory_gb=32, max_shared_gb=4)

    assert machine_tasks.Update_machine(machine.id, max_shared_gb=8, max_memory_gb=8) is True

    db_session.expire_all()
    refreshed = db_session.get(Machine, machine.id)
    assert refreshed.max_shared_gb == 8
    assert refreshed.max_memory_gb == 8


def test_update_machine_skips_comparison_when_memory_limit_is_null(db_session):
    """旧记录没有内存上限（NULL）→ 保持空值语义：跳过比较，也不发明全局默认上限。

    显式传 null 也不写入（仓库层跳过 None）：记录仍是 NULL → 仍视为未知、不拒绝。
    """
    machine = create_machine(max_memory_gb=None, max_shared_gb=None)

    assert machine_tasks.Update_machine(machine.id, max_shared_gb=16) is True
    db_session.expire_all()
    assert db_session.get(Machine, machine.id).max_shared_gb == 16

    # 显式传 null 内存上限：仓库层不覆盖（仍 NULL）→ 未知语义保留、不拒绝。
    assert machine_tasks.Update_machine(machine.id, max_memory_gb=None) is True
    db_session.expire_all()
    assert db_session.get(Machine, machine.id).max_memory_gb is None


def test_update_machine_rejects_null_shared_with_memory_lowered(db_session):
    """显式 null 共享 ≠ 本次不约束：它不写入，落库后仍是 16，与 mem=8 组合即越界。"""
    machine = create_machine(max_memory_gb=32, max_shared_gb=16, machine_name="null_shared_before")

    with pytest.raises(ValueError, match="cannot be greater") as excinfo:
        machine_tasks.Update_machine(
            machine.id, max_shared_gb=None, max_memory_gb=8, machine_name="null_shared_after"
        )

    assert getattr(excinfo.value, "error_reason") == "update_failed"
    db_session.expire_all()
    refreshed = db_session.get(Machine, machine.id)
    assert refreshed.max_shared_gb == 16
    assert refreshed.max_memory_gb == 32
    assert refreshed.machine_name == "null_shared_before"


def test_update_machine_rejects_null_memory_with_shared_raised(db_session):
    """显式 null 内存 ≠ 本次不约束：它不写入，落库后仍是 32，与 shared=40 组合即越界。"""
    machine = create_machine(max_memory_gb=32, max_shared_gb=16)

    with pytest.raises(ValueError, match="cannot be greater") as excinfo:
        machine_tasks.Update_machine(machine.id, max_memory_gb=None, max_shared_gb=40)

    assert getattr(excinfo.value, "error_reason") == "update_failed"
    db_session.expire_all()
    refreshed = db_session.get(Machine, machine.id)
    assert refreshed.max_shared_gb == 16
    assert refreshed.max_memory_gb == 32


def test_update_machine_sets_maintenance_switch(db_session):
    # 维护态为纯开关，不写入 machine_status。
    machine = create_machine(machine_status=MachineStatus.ONLINE, machine_description="old")

    assert machine_tasks.Update_machine(machine.id, is_maintenance=True, machine_description="new") is True

    db_session.expire_all()
    refreshed = db_session.get(Machine, machine.id)
    assert refreshed.machine_status == MachineStatus.ONLINE
    assert refreshed.is_maintenance is True
    assert refreshed.machine_description == "new"


def _update_machine_log_count(db_session, machine_id: int) -> int:
    return db_session.query(OperationLog).filter_by(
        operation="update_machine", target_id=machine_id
    ).count()


def test_update_machine_no_op_writes_no_audit_row(db_session):
    """**值没变就不落任何痕迹**（2026-09 决策）。

    链路在断线期间每 30s 重试一次拨号，每次都报同一个 OFFLINE。这些"什么都没发生"的记录
    曾把 op-log 灌满（实测一次断网几百行），把真正的审计事件埋在下面。调用方要的是
    "确保它是这个状态"，满足了就无须写库、无须记账。
    """
    machine = create_machine(machine_status=MachineStatus.OFFLINE)
    db_session.commit()
    baseline = _update_machine_log_count(db_session, machine.id)

    for _ in range(3):
        assert machine_tasks.Update_machine(
            machine.id, machine_status=MachineStatus.OFFLINE
        ) is True

    db_session.expire_all()
    assert _update_machine_log_count(db_session, machine.id) == baseline, \
        "无变化的状态上报不该产生 op-log 行"
    assert db_session.get(Machine, machine.id).machine_status == MachineStatus.OFFLINE


def test_update_machine_real_change_still_logs(db_session):
    """真变化照记——去重去的是"什么都没发生"，不是审计本身。"""
    machine = create_machine(machine_status=MachineStatus.OFFLINE)
    db_session.commit()
    baseline = _update_machine_log_count(db_session, machine.id)

    assert machine_tasks.Update_machine(machine.id, machine_status=MachineStatus.ONLINE) is True

    db_session.expire_all()
    assert _update_machine_log_count(db_session, machine.id) == baseline + 1
    assert db_session.get(Machine, machine.id).machine_status == MachineStatus.ONLINE


def test_update_machine_no_op_still_reconciles_the_unavailable_window(db_session):
    """无变化的调用**只是不记账**；写库与窗口对账一件不少。

    去重的作用域**只有那条审计**——把一个"看起来什么都没发生"的上报整个早退，
    等于把出窗结算一起省掉。

    这两件事必须分开：窗口的开关与状态字段的值是两回事——**播种**会在状态早已是 ONLINE 的
    情况下开出一个窗口（Ctrl 停机期间进窗的兜底），那个窗口只能靠下一次上报来闭合。
    把无变化调用整个早退，窗口就永远合不上、顺延不计、清理提前触发。

    这条守的正是那个坑：一个"看起来什么都没发生"的上报，实际承担着出窗结算。
    """
    from datetime import datetime, timedelta

    from ...models.container_ssh_login import ContainerSSHLogin
    from ...repositories import container_ssh_login_repo
    from ..factories import create_container_graph

    _root, machine, container = create_container_graph()
    db_session.add(ContainerSSHLogin(
        machine_id=machine.id, container_id=container.id,
        last_ssh_login_time="2026-01-01T00:00:00", deferral_seconds=0,
    ))
    db_session.commit()

    # 机器当前就是 ONLINE，但窗口是开着的（模拟播种开的窗）
    opened_at = datetime.utcnow() - timedelta(hours=5)
    with session_scope() as session:
        session.get(Machine, machine.id).unavailable_since = opened_at
        session.get(Machine, machine.id).machine_status = MachineStatus.ONLINE
    db_session.commit()
    baseline = _update_machine_log_count(db_session, machine.id)

    assert machine_tasks.Update_machine(machine.id, machine_status=MachineStatus.ONLINE) is True

    db_session.expire_all()
    # ① 不记账
    assert _update_machine_log_count(db_session, machine.id) == baseline
    # ② 但窗口必须被闭合、顺延必须结算（约 5 小时）
    assert db_session.get(Machine, machine.id).unavailable_since is None
    rec = container_ssh_login_repo.get_by_machine_container(machine.id, container.id, session=db_session)
    assert abs((rec.deferral_seconds or 0) - 5 * 3600) <= 5


def test_update_machine_rejects_maintenance_as_machine_status(db_session):
    machine = create_machine(machine_status=MachineStatus.ONLINE)

    with pytest.raises(ValueError, match="is_maintenance"):
        machine_tasks.Update_machine(machine.id, machine_status="maintenance")


def test_set_maintenance_updates_switch_without_status_change(db_session):
    machine = create_machine(machine_status=MachineStatus.ONLINE, is_maintenance=False)

    assert machine_tasks.Set_maintenance(machine.id, True) is True

    db_session.expire_all()
    refreshed = db_session.get(Machine, machine.id)
    assert refreshed.machine_status == MachineStatus.ONLINE
    assert refreshed.is_maintenance is True


def test_set_maintenance_missing_machine_returns_false(db_session):
    assert machine_tasks.Set_maintenance(999999, True) is False


# 换向前的 is_machine_online_remote / handle_node_ws 用例已随探活族与 WSS 服务端接收
# 路径一并删除；链路生命周期（拨号置 ONLINE、断开置 OFFLINE、退避、集合对齐）改由
# test/machine/test_node_link.py 覆盖。
#
# 下文 list_machine_bref 各例原先用「is_machine_online_remote 一旦被调用即抛断言」
# 来钉住「读面不打 Node」。换向后该函数已不存在，读面只读 DB 状态是结构性成立的，
# 故守卫随之移除，断言本身保留。


def test_apply_container_status_snapshot_marks_db_container_missing_on_node_pending(db_session):
    machine = create_machine()
    container = create_container(machine=machine, name="missing_on_node", status=ContainerStatus.CREATING)
    container_id = container.id

    # 非空快照中缺该容器 → 只标待核实，保留有效记录与关联
    result = node_comms.apply_container_status_snapshot({"other_container": {"status": "online"}}, machine.id)

    db_session.expire_all()
    assert result["vanished"] == 1
    retained = containers_repo.get_by_id(container_id, session=db_session, include_invalid=True)
    assert retained is not None
    assert retained.is_valid is True
    assert retained.status_source == "snapshot_missing"
    assert retained.status_unknown_since is not None
    assert retained.deleted_trigger is None


def test_apply_container_status_snapshot_ignores_empty_snapshot(db_session):
    # 数据通路对账契约 C1：空 dict 不触发 vanished（Node 契约不发出空 dict；防御性跳过）
    machine = create_machine()
    container = create_container(machine=machine, name="keep_on_empty", status=ContainerStatus.ONLINE)
    container_id = container.id

    result = node_comms.apply_container_status_snapshot({}, machine.id)

    db_session.expire_all()
    assert result["vanished"] == 0
    assert result["failed"] == 0
    assert db_session.get(Container, container_id) is not None


def test_apply_container_status_snapshot_collect_error_sets_machine_flag_not_container_status(db_session):
    # 数据通路对账契约 C1（机器轴）：collect_error 形状 → 置位机器 collect_error_at，
    # 不动容器 DB 状态（保持最后已知值，非容器诊断）
    machine = create_machine()
    c1 = create_container(machine=machine, name="err_c1", status=ContainerStatus.ONLINE)
    c2 = create_container(machine=machine, name="err_c2", status=ContainerStatus.CREATING)

    result = node_comms.apply_container_status_snapshot({"collect_error": "collect_failed"}, machine.id)

    db_session.expire_all()
    assert result["failed"] == 0
    assert db_session.get(Machine, machine.id).collect_error_at is not None
    assert db_session.get(Container, c1.id).container_status == ContainerStatus.ONLINE
    assert db_session.get(Container, c2.id).container_status == ContainerStatus.CREATING


def test_apply_container_status_snapshot_normal_snapshot_clears_collect_error(db_session):
    # 数据通路对账契约 C1（恢复）：正常快照清除机器 collect_error_at，状态照常覆盖
    machine = create_machine()
    container = create_container(machine=machine, name="recover_c", status=ContainerStatus.ONLINE)
    with session_scope() as session:
        machine_repo.update_machine(machine.id, collect_error_at=datetime(2026, 8, 24), session=session)

    result = node_comms.apply_container_status_snapshot({"recover_c": {"status": "offline"}}, machine.id)

    db_session.expire_all()
    assert result["updated"] == 1
    machine_row = db_session.get(Machine, machine.id)
    assert machine_row.collect_error_at is None
    assert db_session.get(Container, container.id).container_status == ContainerStatus.OFFLINE


def test_apply_container_status_snapshot_unknown_sets_marker_keeps_last_status(db_session):
    # 容器轴 unknown（2026-09-03，仿机器 collect_error）：unknown 帧只落标记列，
    # 不覆盖 container_status（最后已知为真），展示派生 status_unknown
    machine = create_machine()
    container = create_container(machine=machine, name="unknown_c", status=ContainerStatus.ONLINE)
    container_id = container.id

    result = node_comms.apply_container_status_snapshot(
        {"unknown_c": {"status": "unknown", "status_source": "cold_start_verify", "unknown_since": "2026-09-03T01:20:00"}},
        machine.id,
    )

    db_session.expire_all()
    row = db_session.get(Container, container_id)
    assert result["updated"] == 1
    assert row.container_status == ContainerStatus.ONLINE  # 不被覆盖
    assert row.status_source == "cold_start_verify"
    assert row.status_unknown_since is not None

    # 同一标记重复推送（心跳）→ 不重复写
    result2 = node_comms.apply_container_status_snapshot(
        {"unknown_c": {"status": "unknown", "status_source": "cold_start_verify", "unknown_since": "2026-09-03T01:20:00"}},
        machine.id,
    )
    assert result2["updated"] == 0


def test_apply_container_status_snapshot_concrete_status_clears_unknown_marker(db_session):
    # 容器轴 unknown 恢复：具体状态帧（probe 通过 online）→ 清除标记并覆盖状态
    machine = create_machine()
    container = create_container(machine=machine, name="unknown_recover", status=ContainerStatus.ONLINE)
    container_id = container.id
    with session_scope() as session:
        containers_repo.update_container(
            container_id,
            status_unknown_since=datetime(2026, 9, 3, 1, 20),
            status_source="cold_start_verify",
            session=session,
        )

    result = node_comms.apply_container_status_snapshot(
        {"unknown_recover": {"status": "online"}}, machine.id,
    )

    db_session.expire_all()
    row = db_session.get(Container, container_id)
    assert result["updated"] == 1
    assert row.status_unknown_since is None
    assert row.status_source is None
    assert row.container_status == ContainerStatus.ONLINE


def test_apply_container_status_snapshot_collect_error_without_machine_id_skipped(db_session):
    machine = create_machine()
    container = create_container(machine=machine, name="err_no_mid", status=ContainerStatus.ONLINE)

    result = node_comms.apply_container_status_snapshot({"collect_error": "collect_failed"}, None)

    db_session.expire_all()
    assert result["failed"] == 0
    assert db_session.get(Machine, machine.id).collect_error_at is None
    assert db_session.get(Container, container.id).container_status == ContainerStatus.ONLINE


def test_apply_snapshot_batch_drops_frame_on_unresolved_uid(db_session):
    # 数据通路对账契约 C5：node_uid 归位失败 → 整帧丢弃（不降级 name 查找）
    machine = create_machine()
    container = create_container(machine=machine, name="no_uid_c", status=ContainerStatus.ONLINE)
    container_id = container.id

    result = node_comms.apply_snapshot_batch({
        "type": "snapshot_batch",
        "node_uid": "does-not-exist",
        "payload": [{"type": "snapshot", "topic": "container_status",
                     "payload": {"no_uid_c": {"status": "offline"}}}],
    })

    db_session.expire_all()
    assert result == {}
    assert db_session.get(Container, container_id).container_status == ContainerStatus.ONLINE


def test_apply_snapshot_batch_dispatches_with_resolved_uid(db_session):
    machine = create_machine()
    with session_scope() as session:
        machine_repo.update_machine(machine.id, node_uid="uid-ok", session=session)
    container = create_container(machine=machine, name="uid_ok_c", status=ContainerStatus.ONLINE)

    result = node_comms.apply_snapshot_batch({
        "type": "snapshot_batch",
        "node_uid": "uid-ok",
        "payload": [{"type": "snapshot", "topic": "container_status",
                     "payload": {"uid_ok_c": {"status": "offline"}}}],
    })

    db_session.expire_all()
    assert result["container_status"]["updated"] == 1
    assert db_session.get(Container, container.id).container_status == ContainerStatus.OFFLINE


def test_apply_sys_snapshot_touches_last_seen_with_throttle(db_session, monkeypatch):
    from ...services.container_module.node_comms_modules import snapshots as snapshots_module

    machine = create_machine()
    monkeypatch.setattr(node_comms, "_post_runtime_buffer", lambda *args, **kwargs: None)
    snapshots_module._last_seen_written.pop(machine.id, None)
    try:
        node_comms.apply_sys_snapshot({"cpu": {"cores": 8}}, machine.id)
        db_session.expire_all()
        first_seen = db_session.get(Machine, machine.id).last_seen_at
        assert first_seen is not None

        # 60s 节流：紧接着的 sys_snapshot 不应重复写库。
        node_comms.apply_sys_snapshot({"cpu": {"cores": 8}}, machine.id)
        db_session.expire_all()
        assert db_session.get(Machine, machine.id).last_seen_at == first_seen
    finally:
        snapshots_module._last_seen_written.pop(machine.id, None)


def test_apply_snapshot_batch_sys_snapshot_touches_once(db_session, monkeypatch):
    machine = create_machine()
    with session_scope() as session:
        machine_repo.update_machine(machine.id, node_uid="uid-sys-heartbeat", session=session)
    calls = []
    monkeypatch.setattr(node_comms, "_post_runtime_buffer", lambda *args, **kwargs: None)
    monkeypatch.setattr(node_comms, "_touch_machine_last_seen", lambda machine_id: calls.append(machine_id))

    node_comms.apply_snapshot_batch({
        "type": "snapshot_batch",
        "node_uid": "uid-sys-heartbeat",
        "payload": [{
            "type": "snapshot",
            "topic": "sys_snapshot",
            "payload": {"cpu": {"cores": 8}},
        }],
    })

    assert calls == [machine.id]


def test_consume_link_malformed_frames_do_not_raise(monkeypatch, db_session):
    # 契约 C7：坏帧（非 JSON/非 dict/数组）→ 帧级容错丢弃，不杀链路；
    # 只有最后一次 receive 的断开异常才结束消费循环
    uid = "link-badframe-uid"
    machine = create_machine(machine_status=MachineStatus.ONLINE)
    with session_scope() as session:
        machine_repo.update_machine(machine.id, node_uid=uid, session=session)

    ws = _FramesThenRaiseWebSocket(uid, ["{not json", '"hello"', "[]"])
    with pytest.raises(RuntimeError, match="wss closed"):
        asyncio.run(node_comms._consume_link(ws, uid, machine.id))

    db_session.expire_all()
    assert db_session.get(Machine, machine.id).machine_status == MachineStatus.ONLINE


def test_consume_link_read_timeout_closes_socket(monkeypatch, db_session):
    # 契约 C4：半开连接（receive 挂起）→ wait_for 超时 → 消费循环以超时结束，
    # 由 run_machine_link 接手置 OFFLINE 并退避重连
    uid = "link-timeout-uid"
    machine = create_machine(machine_status=MachineStatus.ONLINE)
    with session_scope() as session:
        machine_repo.update_machine(machine.id, node_uid=uid, session=session)
    monkeypatch.setattr(CommsConfig, "WSS_READ_TIMEOUT", 0.01)

    class _HangingWebSocket(_ClosingWebSocket):
        async def recv(self):
            await asyncio.sleep(3600)

    ws = _HangingWebSocket(uid)
    with pytest.raises(asyncio.TimeoutError):
        asyncio.run(node_comms._consume_link(ws, uid, machine.id))

    # 消费循环只负责结束；置 OFFLINE 由 run_machine_link 的断开路径负责
    db_session.expire_all()
    assert db_session.get(Machine, machine.id).machine_status == MachineStatus.ONLINE


def test_enqueue_frame_drops_oldest_when_full():
    # 契约 C7：队列满时丢最旧（快照幂等覆盖，丢旧不丢新），receive 永不阻塞
    q = asyncio.Queue(maxsize=2)
    node_comms._enqueue_frame(q, {"seq": 1})
    node_comms._enqueue_frame(q, {"seq": 2})
    node_comms._enqueue_frame(q, {"seq": 3})

    assert q.qsize() == 2
    assert q.get_nowait() == {"seq": 2}
    assert q.get_nowait() == {"seq": 3}


def test_consume_frames_applies_snapshot_and_delete(monkeypatch):
    # 契约 C7：单消费者串行处理（快照落库线程化，事件循环只 receive）
    applied = []
    monkeypatch.setattr(node_comms, "apply_snapshot_batch", lambda batch: applied.append(batch))
    monkeypatch.setattr(websocket, "_handle_container_vanish", lambda name, machine_id=None, **kwargs: applied.append(("del", name)))
    q = asyncio.Queue()
    q.put_nowait({"type": "snapshot_batch", "payload": [1]})
    q.put_nowait({"type": "delete", "container_name": "ghost_c"})

    async def _run():
        task = asyncio.create_task(node_comms._consume_frames(q, "uid", machine_id=7))
        # 帧处理走 asyncio.to_thread（真实执行器往返），固定时长的 sleep 在负载高的
        # CI 上可能赶不上第二帧 → 改为等"队列被消费完"（task_done 驱动），这才是
        # 契约本身；真卡死则按超时响亮失败，而不是静默丢帧。
        await asyncio.wait_for(q.join(), timeout=5)
        task.cancel()
        try:
            await task
        except asyncio.CancelledError:
            pass

    asyncio.run(_run())
    assert applied == [{"type": "snapshot_batch", "payload": [1]}, ("del", "ghost_c")]


def test_apply_container_status_snapshot_transition_states_kept_last_known(db_session):
    # 契约 C8：pausing/unpausing 显式跳过，DB 保持最后已知值（终态由下一帧收敛）
    machine = create_machine()
    c1 = create_container(machine=machine, name="pausing_c", status=ContainerStatus.ONLINE)
    c2 = create_container(machine=machine, name="unpausing_c", status=ContainerStatus.PAUSED)

    result = node_comms.apply_container_status_snapshot(
        {"pausing_c": {"status": "pausing"}, "unpausing_c": {"status": "unpausing"}},
        machine.id,
    )

    db_session.expire_all()
    assert result["skipped"] == 2
    assert db_session.get(Container, c1.id).container_status == ContainerStatus.ONLINE
    assert db_session.get(Container, c2.id).container_status == ContainerStatus.PAUSED


def test_node_emittable_statuses_covered_by_ctrl_mapping(monkeypatch):
    """契约 C8：当前 Node 生产路径实际发出的状态 ⊆ Ctrl 映射表 ∪ 显式跳过集。

    使用 Node 当前公共缓存/快照生产方法生成 creating/building/stopping/pausing/
    unpausing/online 状态，再取 Node `build_status_snapshot` 的真实 payload；
    同时覆盖 Node 当前 docker 状态映射与状态枚举。新增状态未处置会明确失败。
    """
    old_dont_write_bytecode = sys.dont_write_bytecode
    sys.dont_write_bytecode = True
    try:
        pytest.importorskip("FuxiYu_NodeKernel", reason="NodeKernel 仓库不在本机")
        from FuxiYu_NodeKernel import extensions as node_extensions
        from FuxiYu_NodeKernel.constant import ContainerStatus as NodeContainerStatus
        from FuxiYu_NodeKernel.docker_operates import status_cache as node_status_cache
        from FuxiYu_NodeKernel.docker_operates.docker_fact import DockerFact
        from FuxiYu_NodeKernel.network import wss as node_wss
    finally:
        sys.dont_write_bytecode = old_dont_write_bytecode

    cache = node_status_cache.ContainerStatusCache()
    cache.accept_action("node_building", "create", "building", create=True)
    cache.accept_action("node_creating", "create", "creating", create=True)
    cache.accept_action("node_stopping", "stop", "stopping")
    cache.accept_action("node_pausing", "pause", "pausing")
    cache.accept_action("node_unpausing", "unpause", "unpausing")
    ticket = cache.issue_observation("node_online", "probe")
    fact = DockerFact(
        docker_id="id-node-online",
        status="running",
        running=True,
        paused=False,
        restarting=False,
        dead=False,
        started_at="2026-10-18T00:00:00Z",
        pid=123,
    )
    assert cache.publish_observed("node_online", ticket, fact, mark_ready=True)

    monkeypatch.setattr(node_extensions, "status_cache", cache)
    snapshot = node_wss.build_status_snapshot()
    emitted = {entry["status"] for entry in snapshot["payload"].values()}

    emittable = {item.value for item in NodeContainerStatus}
    emittable |= set(node_status_cache._DOCKER_STATUS_TO_APP.values())
    emittable |= emitted
    covered = set(node_comms._NODE_STATUS_TO_CTRL) | set(node_comms._NODE_STATUS_SKIP)
    uncovered = emittable - covered
    assert not uncovered, f"Node 可发状态未覆盖: {uncovered}"


def test_apply_container_status_snapshot_ignores_unknown_node_container(db_session, monkeypatch):
    machine = create_machine()
    published = []
    monkeypatch.setattr(node_comms, "_post_runtime_buffer", lambda endpoint, payload: published.append((payload["machine_id"], payload["snapshot"])))

    result = node_comms.apply_container_status_snapshot(
        {"unknown_on_ctrl": {"status": "online", "runtime_metrics": {"cpu_usage_percent": 50}}},
        machine.id,
    )

    assert result["updated"] == 0
    assert result["skipped"] == 1
    assert result["vanished"] == 0
    assert node_comms.get_cached_container_runtime_metrics(machine.id, "unknown_on_ctrl") is None
    assert published == []


def test_apply_container_status_snapshot_caches_known_container_runtime_metrics(db_session, monkeypatch):
    machine = create_machine()
    create_container(machine=machine, name="metrics_on_ctrl", status=ContainerStatus.ONLINE)
    published = []
    monkeypatch.setattr(node_comms, "_post_runtime_buffer", lambda endpoint, payload: published.append((payload["machine_id"], payload["snapshot"])))

    result = node_comms.apply_container_status_snapshot(
        {
            "metrics_on_ctrl": {
                "status": "online",
                "runtime_metrics": {
                    "cpu_usage_percent": 12.5,
                    "memory_usage_percent": 40,
                    "gpu": {
                        "device_ids": ["0"],
                        "devices": [{"index": 0, "utilization_gpu_percent": 70}],
                    },
                },
            }
        },
        machine.id,
    )

    assert result["updated"] == 1
    assert published == [
        (
            machine.id,
            {
                "metrics_on_ctrl": {
                    "status": "online",
                    "runtime_metrics": {
                        "cpu_usage_percent": 12.5,
                        "memory_usage_percent": 40,
                        "gpu": {
                            "device_ids": ["0"],
                            "devices": [{"index": 0, "utilization_gpu_percent": 70}],
                        },
                    },
                },
            },
        )
    ]
    node_comms.write_container_runtime_buffer(machine.id, published[0][1])
    cached = node_comms.get_cached_container_runtime_metrics(machine.id, "metrics_on_ctrl")
    assert cached["cpu_usage_percent"] == 12.5
    assert cached["gpu"]["devices"][0]["utilization_gpu_percent"] == 70


def test_apply_container_status_snapshot_suppresses_runtime_metrics_when_machine_not_online(db_session, monkeypatch):
    machine = create_machine(machine_status=MachineStatus.OFFLINE)
    create_container(machine=machine, name="offline_metrics_on_ctrl", status=ContainerStatus.ONLINE)
    published = []
    monkeypatch.setattr(node_comms, "_post_runtime_buffer", lambda endpoint, payload: published.append((payload["machine_id"], payload["snapshot"])))

    result = node_comms.apply_container_status_snapshot(
        {
            "offline_metrics_on_ctrl": {
                "status": "online",
                "runtime_metrics": {
                    "cpu_usage_percent": 88,
                    "gpu": {
                        "device_ids": ["0"],
                        "devices": [{"index": 0, "utilization_gpu_percent": 70}],
                    },
                },
            }
        },
        machine.id,
    )

    assert result["updated"] == 1
    assert published == [
        (
            machine.id,
            {
                "offline_metrics_on_ctrl": {
                    "status": "online",
                    "failed_reason": None,
                    "failed_detail": None,
                },
            },
        )
    ]
    node_comms.write_container_runtime_buffer(machine.id, published[0][1])
    assert node_comms.get_cached_container_runtime_metrics(machine.id, "offline_metrics_on_ctrl") is None


def test_write_container_runtime_buffer_clears_named_runtime_metrics(db_session):
    machine = create_machine()
    node_comms.write_container_runtime_buffer(
        machine.id,
        {"buffer_clear_c": {"status": "online", "runtime_metrics": {"cpu_usage_percent": 50}}},
    )
    assert node_comms.get_cached_container_runtime_metrics(machine.id, "buffer_clear_c") == {"cpu_usage_percent": 50}

    node_comms.write_container_runtime_buffer(
        machine.id,
        {"buffer_clear_c": {"status": "online", "failed_reason": None, "failed_detail": None}},
    )

    assert node_comms.get_cached_container_runtime_metrics(machine.id, "buffer_clear_c") is None


def test_internal_runtime_api_writes_container_and_machine_buffers(client, db_session):
    machine = create_machine()
    container_payload = {
        "machine_id": machine.id,
        "snapshot": {
            "api_buffer_c": {
                "status": "online",
                "runtime_metrics": {"cpu_usage_percent": 18.5},
            },
        },
    }
    machine_payload = {
        "machine_id": machine.id,
        "snapshot": {"cpu": {"usage_percent": 22.0}},
    }

    c_resp = client.post("/api/internal/runtime/containers", json=container_payload)
    m_resp = client.post("/api/internal/runtime/machines", json=machine_payload)

    assert c_resp.status_code == 200
    assert c_resp.json()["updated"] == 1
    assert m_resp.status_code == 200
    assert m_resp.json()["updated"] == 1
    assert node_comms.get_cached_container_runtime_metrics(machine.id, "api_buffer_c") == {"cpu_usage_percent": 18.5}
    assert node_comms.get_cached_machine_runtime_snapshot(machine.id) == {"cpu": {"usage_percent": 22.0}}


def test_apply_container_status_snapshot_accepts_restarting(db_session):
    machine = create_machine()
    container = create_container(machine=machine, name="restarting_on_node", status=ContainerStatus.ONLINE)

    result = node_comms.apply_container_status_snapshot(
        {"restarting_on_node": {"status": ContainerStatus.RESTARTING.value}},
        machine.id,
    )

    db_session.expire_all()
    assert result["updated"] == 1
    assert result["skipped"] == 0
    assert result["vanished"] == 0
    assert db_session.get(Container, container.id).container_status == ContainerStatus.RESTARTING


def test_apply_container_status_snapshot_persists_failed_diagnostics(db_session):
    machine = create_machine()
    container = create_container(machine=machine, name="build_failed_on_node", status=ContainerStatus.BUILDING)

    result = node_comms.apply_container_status_snapshot(
        {
            "build_failed_on_node": {
                "status": ContainerStatus.FAILED.value,
                "failed_reason": "build_failed",
                "failed_detail": "docker build failed",
            }
        },
        machine.id,
    )

    db_session.expire_all()
    refreshed = db_session.get(Container, container.id)
    assert result["updated"] == 1
    assert result["failed"] == 1
    assert result["vanished"] == 0
    assert refreshed.container_status == ContainerStatus.FAILED
    assert refreshed.failed_reason == "build_failed"
    assert refreshed.failed_detail == "docker build failed"


def test_apply_container_status_snapshot_clears_failed_diagnostics_on_recovery(db_session):
    machine = create_machine()
    container = create_container(machine=machine, name="recover_failed_diag", status=ContainerStatus.FAILED)
    with session_scope() as session:
        containers_repo.update_container(
            container.id,
            container_status=ContainerStatus.FAILED,
            failed_reason="build_failed",
            failed_detail="docker build failed",
            session=session,
        )

    result = node_comms.apply_container_status_snapshot(
        {"recover_failed_diag": {"status": ContainerStatus.ONLINE.value}},
        machine.id,
    )

    db_session.expire_all()
    refreshed = db_session.get(Container, container.id)
    assert result["updated"] == 1
    assert refreshed.container_status == ContainerStatus.ONLINE
    assert refreshed.failed_reason is None
    assert refreshed.failed_detail is None


def test_list_machine_bref_does_not_probe_or_mutate_offline_machine(monkeypatch, db_session):
    machine = create_machine(machine_status=MachineStatus.OFFLINE)

    result, total_pages = machine_tasks.List_all_machine_bref_information(0, 10)

    assert total_pages == 1
    assert result[0].id == machine.id
    assert result[0].machine_status == MachineStatus.OFFLINE.value
    db_session.expire_all()
    assert db_session.get(Machine, machine.id).machine_status == MachineStatus.OFFLINE


def test_list_machine_bref_keeps_online_machine_and_containers_without_probe(monkeypatch, db_session):
    machine = create_machine(machine_status=MachineStatus.ONLINE)
    container = create_container(machine=machine, status=ContainerStatus.ONLINE)

    result, _ = machine_tasks.List_all_machine_bref_information(0, 10)

    assert result[0].machine_status == MachineStatus.ONLINE.value
    db_session.expire_all()
    assert db_session.get(Machine, machine.id).machine_status == MachineStatus.ONLINE
    assert db_session.get(Container, container.id).container_status == ContainerStatus.ONLINE


def test_list_machine_bref_reads_runtime_snapshot_buffer(monkeypatch, db_session):
    machine = create_machine(machine_status=MachineStatus.ONLINE)
    runtime = {"cpu": {"usage_percent": 33.0}, "gpu": {"devices": [{"index": 0}]}}
    monkeypatch.setattr(node_comms, "get_cached_machine_runtime_snapshot", lambda machine_id: runtime if machine_id == machine.id else None)

    result, _ = machine_tasks.List_all_machine_bref_information(0, 10)

    by_id = {item.id: item for item in result}
    assert by_id[machine.id].runtime_snapshot == runtime


def test_list_machine_bref_keeps_maintenance_flag_without_probe(monkeypatch, db_session):
    machine = create_machine(machine_status=MachineStatus.OFFLINE, is_maintenance=True)

    result, _ = machine_tasks.List_all_machine_bref_information(0, 10)

    assert result[0].machine_status == MachineStatus.OFFLINE.value
    assert result[0].is_maintenance is True


def test_list_machine_bref_online_maintenance_flag_without_probe(monkeypatch, db_session):
    machine = create_machine(machine_status=MachineStatus.ONLINE, is_maintenance=True)

    result, _ = machine_tasks.List_all_machine_bref_information(0, 10)

    assert result[0].machine_status == MachineStatus.ONLINE.value
    assert result[0].is_maintenance is True


def test_list_machine_bref_keeps_machine_status_when_collect_error_exists(db_session):
    online = create_machine(machine_name="ce_online", machine_status=MachineStatus.ONLINE)
    offline = create_machine(machine_name="ce_offline", machine_status=MachineStatus.OFFLINE)
    with session_scope() as session:
        machine_repo.update_machine(online.id, collect_error_at=datetime(2026, 8, 24), session=session)
        machine_repo.update_machine(offline.id, collect_error_at=datetime(2026, 8, 24), session=session)

    result, _ = machine_tasks.List_all_machine_bref_information(0, 10)

    by_name = {m.machine_name: m for m in result}
    assert by_name["ce_online"].machine_status == MachineStatus.ONLINE.value
    assert by_name["ce_offline"].machine_status == MachineStatus.OFFLINE.value

def test_is_machine_collect_error_reads_machine_flag(db_session):
    machine = create_machine()
    assert machine_tasks.is_machine_collect_error(machine.id) is False
    with session_scope() as session:
        machine_repo.update_machine(machine.id, collect_error_at=datetime(2026, 8, 24), session=session)
    db_session.expire_all()
    assert machine_tasks.is_machine_collect_error(machine.id) is True


def test_list_machine_bref_filters_by_machine_search(monkeypatch, db_session):
    target = create_machine(machine_name="search_target", machine_ip="10.20.30.40")
    create_machine(machine_name="other_machine", machine_ip="10.20.30.41")

    by_name, _ = machine_tasks.List_all_machine_bref_information(0, 10, machine_search="target")
    by_ip, _ = machine_tasks.List_all_machine_bref_information(0, 10, machine_search="10.20.30.40")
    by_id, _ = machine_tasks.List_all_machine_bref_information(0, 10, machine_search=str(target.id))

    assert [m.id for m in by_name] == [target.id]
    assert [m.id for m in by_ip] == [target.id]
    assert target.id in [m.id for m in by_id]


def test_list_machine_bref_operator_bypasses_machine_permission(monkeypatch, db_session):
    operator = create_user(operator=True)
    # 模拟建号流程的组绑定：operator 用户加入含 bypass_resource 的组
    from ...repositories import auth_repo
    with session_scope() as session:
        group = auth_repo.ensure_group("operator", "t", session=session)
        auth_repo.ensure_group_entity(group.id, "bypass_resource", session=session)
        auth_repo.ensure_user_group(operator.id, group.id, session=session)
    m1 = create_machine(machine_name="operator_machine_1")
    m2 = create_machine(machine_name="operator_machine_2")

    result, _ = machine_tasks.List_all_machine_bref_information(0, 10, user_id=operator.id)

    assert {m.id for m in result} == {m1.id, m2.id}


def test_apply_sys_snapshot_drift_updates_db_and_trims_limits(db_session, monkeypatch):
    """实际硬件缩水 → 更新 DB 实际值 + trim CPU/内存上限（GPU 数量是事实，许可走三集合、不自动 trim）。"""
    machine = create_machine(
        machine_type=MachineTypes.GPU,
        cpu_core_number=8, memory_size_gb=16, gpu_number=2,
        max_cpu_core_number=8, max_memory_gb=16,
    )
    monkeypatch.setattr(node_comms, "_post_runtime_buffer", lambda *a, **k: None)

    result = node_comms.apply_sys_snapshot({
        "cpu": {"cores": 8, "usage_percent": 10},
        "memory": {"total_gb": 7, "usage_percent": 50},
        "disk": {"bind_mount": {"total_gb": 200, "percent": 20}},
        "gpu": [],
    }, machine.id)

    assert result["drifted"] == 1
    db_session.expire_all()
    m = db_session.get(Machine, machine.id)
    assert m.memory_size_gb == 7      # 实际更新
    assert m.max_memory_gb == 7       # trim
    assert m.gpu_number == 0          # 实际更新
    assert m.gpu_list == []           # gpu_list 事实字段更新
    assert m.cpu_core_number == 8     # 无变化不动
    assert m.max_cpu_core_number == 8
    assert m.disk_size_gb == 200      # disk_size_gb 显示字段更新（bind_mount 分区容量）

    # 第二次同帧：不再视为 drift（已收敛），不重复写
    result2 = node_comms.apply_sys_snapshot({
        "cpu": {"cores": 8},
        "memory": {"total_gb": 7},
        "disk": {"bind_mount": {"total_gb": 200}},
        "gpu": [],
    }, machine.id)
    assert result2["drifted"] == 0


def test_alloc_cascade_drift_then_container_trim(db_session, monkeypatch):
    """规格(3) 全链路（DB 实走）：机器真值 3/上限 5 → 漂移 trim 上限 3；
    容器申请 4 → alloc 沿新上限显示 3 + degraded。两层递进降级。"""
    machine = create_machine(
        machine_type=MachineTypes.GPU,
        cpu_core_number=5, memory_size_gb=5, gpu_number=1,
        max_cpu_core_number=5, max_memory_gb=5,
    )
    container = create_container(machine=machine, name="cascade_c", status=ContainerStatus.ONLINE)
    monkeypatch.setattr(node_comms, "_post_runtime_buffer", lambda *a, **k: None)

    # 层 1：机器真值降级 5 → 3，drift 将 max_* trim 到 3
    result = node_comms.apply_sys_snapshot({
        "cpu": {"cores": 3, "usage_percent": 10},
        "memory": {"total_gb": 3, "usage_percent": 50},
        "disk": {"bind_mount": {"total_gb": 100, "percent": 20}},
        "gpu": [],
    }, machine.id)
    assert result["drifted"] == 1

    # 层 2：容器申请 4，沿已 trim 的新上限派生显示
    from ...services.container_module.utils import derive_allocated_limits
    container.cpu_number = 4
    container.memory_gb = 4
    with session_scope(commit=False) as session:
        m = machine_repo.get_by_id(machine.id, session=session)
    alloc = derive_allocated_limits(container, m)
    assert m.max_cpu_core_number == 3
    assert m.max_memory_gb == 3
    assert alloc["alloc_cpu_number"] == 3
    assert alloc["alloc_memory_gb"] == 3
    assert alloc["alloc_degraded"] is True


def test_apply_sys_snapshot_gpu_enum_updates_gpu_list_not_allow(db_session, monkeypatch):
    """GPU 枚举变化 → 更新 gpu_list/gpu_number（事实），allow_list 不动。"""
    machine = create_machine(
        machine_type=MachineTypes.GPU,
        cpu_core_number=8, memory_size_gb=16, gpu_number=2,
        max_cpu_core_number=8, max_memory_gb=16,
        gpu_allow_list=[0, 1],
    )
    monkeypatch.setattr(node_comms, "_post_runtime_buffer", lambda *a, **k: None)

    result = node_comms.apply_sys_snapshot({
        "cpu": {"cores": 8},
        "memory": {"total_gb": 16},
        "disk": {"bind_mount": {"total_gb": 1024}},
        "gpu": [{"index": 0, "name": "RTX 4060"}],
    }, machine.id)

    assert result["drifted"] == 1
    db_session.expire_all()
    m = db_session.get(Machine, machine.id)
    assert m.gpu_number == 1          # 实际数量更新
    assert m.gpu_list == [0]          # 事实枚举更新
    assert m.gpu_allow_list == [0, 1]  # 许可不动（人工维护）


def test_apply_container_status_snapshot_backfills_port_mappings(db_session):
    """docker 自动分配端口：快照条目带 port/port_mappings → 落库（None 不覆盖现值）。"""
    machine = create_machine()
    container = create_container(machine=machine)

    result = node_comms.apply_container_status_snapshot({
        container.name: {
            "status": "online",
            "port": 32791,
            "port_mappings": [
                {"container_port": 22, "host_port": 32791, "protocol": "tcp"},
                {"container_port": 8888, "host_port": 32792, "protocol": "tcp"},
            ],
        },
    }, machine.id)

    assert result["updated"] == 1
    db_session.expire_all()
    c = db_session.get(Container, container.id)
    assert c.port == 32791
    assert c.port_mappings[1]["container_port"] == 8888

    # 后续帧无端口信息（None）→ 不覆盖 DB 现值
    node_comms.apply_container_status_snapshot({container.name: {"status": "online"}}, machine.id)
    db_session.expire_all()
    c = db_session.get(Container, container.id)
    assert c.port == 32791
    assert c.port_mappings is not None


def test_handle_container_vanish_scoped_to_sending_machine(db_session):
    """名称消失线索限定在发送机器内：跨机器同名容器不被误标或误删。

    容器名只在单机内唯一——机器 A 的容器 X 消失，机器 B 的 delete 帧
    不得改动机器 A 的记录。两条线索都只标待核实，不软删。
    """
    from ...models.containers import Container

    machine_a = create_machine(machine_name="node-a")
    machine_b = create_machine(machine_name="node-b")
    ca = create_container(machine=machine_a, name="shared_name")
    cb = create_container(machine=machine_b, name="shared_name")
    db_session.commit()

    def _valid(cid):
        with session_scope(commit=False) as session:
            return containers_repo.get_by_id(cid, session=session) is not None

    def _retained(cid):
        with session_scope(commit=False) as session:
            return containers_repo.get_by_id(cid, session=session, include_invalid=True)

    # 机器 B 报 shared_name 消失 → 只标机器 B 的容器待核实
    node_comms._handle_container_vanish("shared_name", machine_b.id)

    assert _valid(ca.id), "机器 A 的容器不应被机器 B 的 delete 帧改动"
    assert _retained(ca.id).status_source is None
    assert _valid(cb.id)
    assert _retained(cb.id).status_source == "delete_frame"
    assert _retained(cb.id).status_unknown_since is not None
    # 线索不会写成功删除审计，也不会生成删除快照
    assert db_session.query(OperationLog).filter_by(
        target_id=cb.id, operation=OperationType.DELETE_CONTAINER,
    ).count() == 0

    # 无 machine_id → 拒绝（不降级全局查找）
    node_comms._handle_container_vanish("shared_name")
    assert _retained(ca.id).status_source is None
    assert _retained(cb.id).status_source == "delete_frame"

    # 机器 A 自己的线索只改 A，不删除
    node_comms._handle_container_vanish("shared_name", machine_a.id, source="snapshot_missing")
    assert _valid(ca.id)
    assert _retained(ca.id).status_source == "snapshot_missing"
    assert _retained(cb.id).status_source == "delete_frame"


@pytest.mark.parametrize("endpoint", ["containers", "machines"])
def test_internal_runtime_api_requires_shared_token(client, monkeypatch, endpoint):
    """内部 buffer 端点双重校验：loopback + 共享 token（2026-09 修复）。

    testclient 豁免仅限 TESTING；本地来源无/错 token → 401，正确 token → 200；非本地来源 → 403。
    """
    from ...api import internal_runtime_api

    machine = create_machine()
    payload = {"machine_id": machine.id, "snapshot": {"token_c": {"runtime_metrics": {"cpu_usage_percent": 1.0}}}}

    # 模拟"本地进程"来源 + 关闭 TESTING 豁免（验证 token 本身，而非 testclient 白名单）
    monkeypatch.setattr(internal_runtime_api, "_is_loopback", lambda request: True)
    monkeypatch.setattr(internal_runtime_api.AppConfig, "TESTING", False)
    url = f"/api/internal/runtime/{endpoint}"

    # 无 token → 401
    resp = client.post(url, json=payload)
    assert resp.status_code == 401
    assert resp.json()["error_reason"] == "invalid_token"

    # 错误 token → 401
    resp = client.post(url, json=payload, headers={"X-Internal-Token": "wrong-token"})
    assert resp.status_code == 401

    # 正确 token → 200
    token = node_comms._read_internal_token()
    assert token
    resp = client.post(url, json=payload, headers={"X-Internal-Token": token})
    assert resp.status_code == 200
    assert resp.json()["updated"] == 1

    monkeypatch.setattr(internal_runtime_api, "_is_loopback", lambda request: False)
    resp = client.post(url, json=payload, headers={"X-Internal-Token": token})
    assert resp.status_code == 403
    assert resp.json()["error_reason"] == "forbidden"
