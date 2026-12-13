// SPDX-License-Identifier: MIT
pragma solidity ^0.8.35;

/// @title IAgentRole
/// @notice Interface for managing authorized agents.
interface IAgentRole {
    event AgentAdded(address indexed agent);
    event AgentRemoved(address indexed agent);

    function addAgent(address agent) external;

    function removeAgent(address agent) external;

    function isAgent(address agent) external view returns (bool);
}
